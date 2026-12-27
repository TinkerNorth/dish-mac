// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.
//
// Zero-copy decoded frame mailbox (`CVPixelBuffer` from VideoToolbox -> Metal),
// lock-free hardware cursor mailbox (`CURSOR 0x07` + standard-shape fast path),
// and 128-byte cache-line-padded lock-free MPSC decode-completion ring.

import CoreVideo
import DishCore
import Foundation

/// One zero-copy decoded NV12 (8-bit SDR), P010 (10-bit HDR10), or YUV 4:4:4
/// video frame ready for off-main Metal presentation.
package final class ScreenDecodedFrame: @unchecked Sendable {
    package let pixelBuffer: CVPixelBuffer
    package let frameNumber: UInt32
    package let width: Int
    package let height: Int
    package let deliveredAtUs: UInt64
    package let isHdr10: Bool
    package let isChroma444: Bool

    package init(
        pixelBuffer: CVPixelBuffer,
        frameNumber: UInt32,
        deliveredAtUs: UInt64,
        isHdr10: Bool = false,
        isChroma444: Bool = false
    ) {
        self.pixelBuffer = pixelBuffer
        self.frameNumber = frameNumber
        width = CVPixelBufferGetWidth(pixelBuffer)
        height = CVPixelBufferGetHeight(pixelBuffer)
        self.deliveredAtUs = deliveredAtUs
        let format = CVPixelBufferGetPixelFormatType(pixelBuffer)
        let format10Bit = format == kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange
            || format == kCVPixelFormatType_444YpCbCr10BiPlanarVideoRange
        let format444 = format == kCVPixelFormatType_444YpCbCr8BiPlanarVideoRange
            || format == kCVPixelFormatType_444YpCbCr10BiPlanarVideoRange
        self.isHdr10 = isHdr10 || format10Bit
        self.isChroma444 = isChroma444 || format444
    }
}

/// Decoded hardware cursor state composited by `PictureMetalRenderer` or applied
/// natively with zero encode lag (`0x07 CURSOR` + `CURSOR_FLAG_STANDARD_SHAPE = 0x04`).
package final class ScreenCursorState: Sendable {
    package let visible: Bool
    package let x: Int
    package let y: Int
    package let hotspotX: Int
    package let hotspotY: Int
    package let shapeGen: UInt16
    package let standardShape: ScreenStandardCursorShape?
    package let rgbaWidth: Int
    package let rgbaHeight: Int
    package let rgbaBytes: Data?

    package init(
        visible: Bool,
        x: Int,
        y: Int,
        hotspotX: Int = 0,
        hotspotY: Int = 0,
        shapeGen: UInt16 = 0,
        standardShape: ScreenStandardCursorShape? = nil,
        rgbaWidth: Int = 0,
        rgbaHeight: Int = 0,
        rgbaBytes: Data? = nil
    ) {
        self.visible = visible
        self.x = x
        self.y = y
        self.hotspotX = hotspotX
        self.hotspotY = hotspotY
        self.shapeGen = shapeGen
        self.standardShape = standardShape
        self.rgbaWidth = rgbaWidth
        self.rgbaHeight = rgbaHeight
        self.rgbaBytes = rgbaBytes
    }
}

/// Wrapper box for a wake closure posted atomically from `PictureMetalRenderer`.
private final class WakeHandlerBox: Sendable {
    let wake: @Sendable () -> Void

    init(_ wake: @escaping @Sendable () -> Void) {
        self.wake = wake
    }
}

/// Lock-free newest-frame & hardware-cursor mailbox bridging `VideoToolboxDecoder`
/// and `ScreenMediaSession` to the off-main RT `PictureMetalRenderer`.
package final class ScreenFrameMailbox: Sendable {
    private let mailbox = Mailbox<ScreenDecodedFrame>()
    private let cursorMailbox = Mailbox<ScreenCursorState>()
    private let wakeBox = WaitFreeBox<WakeHandlerBox>(name: "screen.renderWake")
    private let sequenceWord = AtomicWord.allocatePadded(0)
    private let lastRenderUsWord = AtomicWord.allocatePadded(0)
    private let pacingModeWord = AtomicWord.allocatePadded(1)
    private let videoSizeWord = AtomicWord.allocatePadded(0)
    private let drawableSizeWord = AtomicWord.allocatePadded(0)
    private let drawableScaleMilliWord = AtomicWord.allocatePadded(0)
    private let displayEdrFlag = AtomicBool(false)
    private let redrawRequestedFlag = AtomicBool(true)

    package init() {}

    deinit {
        sequenceWord.deallocatePadded()
        lastRenderUsWord.deallocatePadded()
        pacingModeWord.deallocatePadded()
        videoSizeWord.deallocatePadded()
        drawableSizeWord.deallocatePadded()
        drawableScaleMilliWord.deallocatePadded()
    }

    /// Register or clear the RT render thread wake hook (called on attach/detach).
    package func setRenderWake(_ wake: (@Sendable () -> Void)?) {
        wakeBox.store(wake.map(WakeHandlerBox.init))
    }

    /// Publish a freshly decoded frame from VideoToolbox's static C output callback.
    package func publish(_ frame: ScreenDecodedFrame) {
        let packedSize = (Int64(max(0, frame.width)) << 32) | Int64(max(0, frame.height) & 0xFFFF_FFFF)
        videoSizeWord.storeRelaxed(packedSize)
        mailbox.post(frame)
        sequenceWord.fetchAdd(1)
        triggerWake()
    }

    /// Latest decoded video dimensions `(width, height)` for 1:1 Desktop Mode pointer mapping.
    package var latestVideoSize: (width: Int, height: Int) {
        let packed = videoSizeWord.loadRelaxed()
        return (width: Int((packed >> 32) & 0xFFFF_FFFF), height: Int(packed & 0xFFFF_FFFF))
    }

    /// Publish a hardware cursor position/shape update from `mediaReceive`.
    package func publishCursor(_ cursor: ScreenCursorState) {
        cursorMailbox.post(cursor)
        triggerWake()
    }

    /// Consume the newest frame if one arrived since the last draw.
    package func takeLatest() -> ScreenDecodedFrame? {
        mailbox.take()
    }

    /// Consume the newest hardware cursor state if updated since the last draw.
    package func takeLatestCursor() -> ScreenCursorState? {
        cursorMailbox.take()
    }

    /// Publish desired drawable pixel dimensions and backing scale from `@MainActor`
    /// so `ScreenRenderThread` exclusively owns `CAMetalLayer.drawableSize` and
    /// `contentsScale` inside its own `CATransaction`.
    package func updateDrawableMetrics(widthPx: Int, heightPx: Int, backingScale: Double) {
        let clampedW = max(1, min(16384, widthPx))
        let clampedH = max(1, min(16384, heightPx))
        let scaleMilli = max(500, min(8000, Int64((backingScale * 1000.0).rounded())))
        let packed = (Int64(clampedW) << 32) | Int64(clampedH)
        let prevSize = drawableSizeWord.exchange(packed)
        let prevScale = drawableScaleMilliWord.exchange(scaleMilli)
        if prevSize != packed || prevScale != scaleMilli {
            markNeedsRedraw()
        }
    }

    /// Desired drawable pixel size and scale published by `PictureMetalHostView`.
    package var desiredDrawableMetrics: (widthPx: Int, heightPx: Int, backingScale: Double) {
        let packed = drawableSizeWord.load()
        let scaleMilli = drawableScaleMilliWord.load()
        return (
            widthPx: Int((packed >> 32) & 0xFFFF_FFFF),
            heightPx: Int(packed & 0xFFFF_FFFF),
            backingScale: Double(scaleMilli) / 1000.0
        )
    }

    /// Whether the active display supports EDR (HDR10 passthrough).
    package var displaySupportsEdr: Bool {
        get { displayEdrFlag.get() }
        set {
            displayEdrFlag.set(newValue)
            markNeedsRedraw()
        }
    }

    /// Request an immediate redraw on the RT render thread (e.g., resize or backing change).
    package func markNeedsRedraw() {
        redrawRequestedFlag.set(true)
        triggerWake()
    }

    /// Consume any pending redraw request flag atomically.
    package func consumeRedrawRequest() -> Bool {
        redrawRequestedFlag.getAndSet(false)
    }

    /// Active frame pacing mode (Lowest Latency sets `displaySyncEnabled = false`).
    package var pacingMode: ScreenFramePacingMode {
        get { Self.decodePacing(pacingModeWord.load()) }
        set {
            pacingModeWord.store(Self.encodePacing(newValue))
            markNeedsRedraw()
        }
    }

    /// Monotonic counter incremented on every published frame.
    package var publishedCount: Int64 {
        sequenceWord.load()
    }

    /// Lock-free record of the last Metal render pass duration in microseconds.
    package func recordRenderDurationUs(_ durationUs: Int) {
        lastRenderUsWord.store(Int64(max(0, durationUs)))
    }

    /// Last Metal render pass duration in microseconds (0 = unmeasured).
    package var lastRenderUs: Int {
        Int(lastRenderUsWord.load())
    }

    /// Discard any unconsumed pending frame or cursor (e.g. on stream stop).
    package func clear() {
        _ = mailbox.take()
        _ = cursorMailbox.take()
        lastRenderUsWord.store(0)
        redrawRequestedFlag.set(true)
    }

    private func triggerWake() {
        wakeBox.withValue { $0?.wake() }
    }

    private static func encodePacing(_ mode: ScreenFramePacingMode) -> Int64 {
        switch mode {
        case .lowestLatency: 0
        case .balanced: 1
        case .smooth: 2
        }
    }

    private static func decodePacing(_ raw: Int64) -> ScreenFramePacingMode {
        switch raw {
        case 0: .lowestLatency
        case 2: .smooth
        default: .balanced
        }
    }
}

/// Outcome pushed from `VideoToolboxDecoder` back to `ScreenMediaSession`
/// without taking a lock on either thread.
enum DecodeCompletionEvent: Sendable {
    case decoded(
        generation: Int64,
        frame: UInt32,
        completeAtUs: UInt64,
        outputAtUs: UInt64,
        decodeUs: Int,
        sendTimeUs: UInt32,
        captureAgeUs: UInt32,
        width: Int,
        height: Int
    )
    case failed(generation: Int64)
}

/// Bounded lock-free MPSC ring (atomic CAS reservation + per-slot readiness
/// sequence + 128-byte padded cursors) carrying decoder completion events.
final class DecodeCompletionRing: @unchecked Sendable {
    private static let capacity = 64
    private static let mask = capacity - 1

    private let storage: UnsafeMutablePointer<DecodeCompletionEvent?>
    private let sequences: UnsafeMutablePointer<Int64>
    private let readPos = AtomicWord.allocatePadded(0)
    private let writePos = AtomicWord.allocatePadded(0)

    init() {
        storage = UnsafeMutablePointer<DecodeCompletionEvent?>.allocate(capacity: Self.capacity)
        storage.initialize(repeating: nil, count: Self.capacity)
        sequences = UnsafeMutablePointer<Int64>.allocate(capacity: Self.capacity)
        for idx in 0 ..< Self.capacity {
            sequences.advanced(by: idx).initialize(to: Int64(idx))
        }
    }

    deinit {
        storage.deinitialize(count: Self.capacity)
        storage.deallocate()
        sequences.deinitialize(count: Self.capacity)
        sequences.deallocate()
        readPos.deallocatePadded()
        writePos.deallocatePadded()
    }

    /// Any producer (`mediaReceive`, `decodeQueue`, or VideoToolbox output thread): lock-free push.
    @discardableResult
    func push(_ event: DecodeCompletionEvent) -> Bool {
        var pos = writePos.loadRelaxed()
        while true {
            let idx = Int(pos) & Self.mask
            let seqWord = AtomicWord(address: sequences.advanced(by: idx))
            let diff = seqWord.load() - pos
            if diff == 0 {
                if writePos.compareExchange(expected: pos, desired: pos + 1) {
                    storage[idx] = event
                    seqWord.store(pos + 1)
                    return true
                }
                pos = writePos.loadRelaxed()
            } else if diff < 0 {
                return false
            } else {
                pos = writePos.loadRelaxed()
            }
        }
    }

    /// Single consumer (`mediaReceive` loop): wait-free pop, or nil when empty.
    func pop() -> DecodeCompletionEvent? {
        let pos = readPos.loadRelaxed()
        let idx = Int(pos) & Self.mask
        let seqWord = AtomicWord(address: sequences.advanced(by: idx))
        guard seqWord.load() == pos + 1 else { return nil }
        let event = storage[idx]
        storage[idx] = nil
        readPos.storeRelaxed(pos + 1)
        seqWord.store(pos + Int64(Self.capacity))
        return event
    }
}
