// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.
//
// Zero-copy decoded frame mailbox (`CVPixelBuffer` from VideoToolbox -> Metal)
// and lock-free SPSC decode-completion ring (`VideoToolbox` callback ->
// `ScreenMediaSession` receive/report loop).

import CoreVideo
import Foundation

/// One zero-copy decoded NV12 (8-bit SDR) or P010 (10-bit HDR10) video frame ready for Metal presentation.
package final class ScreenDecodedFrame: @unchecked Sendable {
    package let pixelBuffer: CVPixelBuffer
    package let frameNumber: UInt32
    package let width: Int
    package let height: Int
    package let deliveredAtUs: UInt64
    package let isHdr10: Bool

    package init(
        pixelBuffer: CVPixelBuffer,
        frameNumber: UInt32,
        deliveredAtUs: UInt64,
        isHdr10: Bool = false
    ) {
        self.pixelBuffer = pixelBuffer
        self.frameNumber = frameNumber
        width = CVPixelBufferGetWidth(pixelBuffer)
        height = CVPixelBufferGetHeight(pixelBuffer)
        self.deliveredAtUs = deliveredAtUs
        let format = CVPixelBufferGetPixelFormatType(pixelBuffer)
        self.isHdr10 = isHdr10 || format == kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange
    }
}

/// Lock-free newest-frame mailbox bridging `VideoToolboxDecoder` output to
/// `PictureMetalRenderer`. Publishing replaces any unconsumed frame cleanly;
/// the consumer retains the last drawn frame so pauses keep showing it.
package final class ScreenFrameMailbox: Sendable {
    private let mailbox = Mailbox<ScreenDecodedFrame>()
    private let sequenceWord = AtomicWord.allocate(0)
    private let lastRenderUsWord = AtomicWord.allocate(0)

    package init() {}

    deinit {
        sequenceWord.deallocate()
        lastRenderUsWord.deallocate()
    }

    /// Publish a freshly decoded frame from VideoToolbox's output callback.
    package func publish(_ frame: ScreenDecodedFrame) {
        mailbox.post(frame)
        sequenceWord.fetchAdd(1)
    }

    /// Consume the newest frame if one arrived since the last draw.
    package func takeLatest() -> ScreenDecodedFrame? {
        mailbox.take()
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

    /// Discard any unconsumed pending frame (e.g. on stream stop).
    package func clear() {
        _ = mailbox.take()
        lastRenderUsWord.store(0)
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
/// sequence) carrying decoder completion events from `decodeQueue` and
/// VideoToolbox's async output threads to the single `mediaReceive` consumer.
final class DecodeCompletionRing: @unchecked Sendable {
    private static let capacity = 64
    private static let mask = capacity - 1

    private let storage: UnsafeMutablePointer<DecodeCompletionEvent?>
    private let sequences: UnsafeMutablePointer<Int64>
    private let readPos = AtomicWord.allocate(0)
    private let writePos = AtomicWord.allocate(0)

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
        readPos.deallocate()
        writePos.deallocate()
    }

    /// Any producer (`decodeQueue` or VideoToolbox output thread): lock-free push.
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
