// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.
//
// Zero-alloc static C VideoToolbox output callback context (64-slot atomic
// occupancy bitmask) supporting H.264, HEVC, AV1 (Apple Silicon M3+/M4+),
// 10-bit P010 HDR10, and YUV 4:4:4 with `kVTDecodeFrame_1xRealTimePlayback`,
// SPS VUI `max_num_reorder_frames = 0` patching, and zero per-frame Swift
// callback closures or intermediate `Data` copies.

import CoreMedia
import CoreVideo
import DishCore
import Foundation
import VideoToolbox

struct VideoMetaSlot {
    var generation: Int64 = 0
    var frameNumber: UInt32 = 0
    var completeAtUs: UInt64 = 0
    var frameIntervalUs: UInt64 = 16667
    var submittedAtUs: UInt64 = 0
    var sendTimeUs: UInt32 = 0
    var captureAgeUs: UInt32 = 0
    var isHdr10 = false
    var isChroma444 = false
}

private struct VideoSubmissionMeta {
    var byteCount = 0
    var meta = VideoMetaSlot()
}

/// Lock-free 64-slot metadata ring bridging submission (`mediaReceive` or
/// `decodeQueue`) to VideoToolbox's static C output callback (`videoDecode`)
/// with zero per-frame closure allocations.
final class VideoCallbackContext: @unchecked Sendable {
    static let slotCount = 64
    private static let slotMask = slotCount - 1

    let frameMailbox: ScreenFrameMailbox
    let completions: DecodeCompletionRing
    let onEventReady: @Sendable () -> Void
    let generationWord = AtomicWord.allocatePadded(0)
    private let nextSlot = AtomicWord.allocate(0)
    private let inFlightMask = AtomicWord.allocatePadded(0)
    private let slots: UnsafeMutablePointer<VideoMetaSlot>

    init(
        frameMailbox: ScreenFrameMailbox,
        completions: DecodeCompletionRing,
        onEventReady: @escaping @Sendable () -> Void
    ) {
        self.frameMailbox = frameMailbox
        self.completions = completions
        self.onEventReady = onEventReady
        slots = UnsafeMutablePointer<VideoMetaSlot>.allocate(capacity: Self.slotCount)
        slots.initialize(repeating: VideoMetaSlot(), count: Self.slotCount)
    }

    deinit {
        slots.deinitialize(count: Self.slotCount)
        slots.deallocate()
        generationWord.deallocatePadded()
        nextSlot.deallocate()
        inFlightMask.deallocatePadded()
    }

    func clearInFlightAfterDrain() {
        inFlightMask.store(0)
    }

    func storeMeta(_ meta: VideoMetaSlot) -> UnsafeMutableRawPointer? {
        let start = Int(nextSlot.loadRelaxed()) & Self.slotMask
        var probe = 0
        while probe < Self.slotCount {
            let idx = (start + probe) & Self.slotMask
            let bit = Int64(bitPattern: UInt64(1) << idx)
            let mask = inFlightMask.load()
            if (mask & bit) == 0 {
                if inFlightMask.compareExchange(expected: mask, desired: mask | bit) {
                    nextSlot.storeRelaxed(Int64((idx + 1) & Self.slotMask))
                    slots[idx] = meta
                    return UnsafeMutableRawPointer(bitPattern: idx + 1)
                }
                continue
            }
            probe += 1
        }
        return nil
    }

    func releaseMeta(_ refCon: UnsafeMutableRawPointer) {
        let encoded = Int(bitPattern: refCon)
        guard encoded >= 1, encoded <= Self.slotCount else { return }
        let bit = Int64(bitPattern: UInt64(1) << (encoded - 1))
        var mask = inFlightMask.load()
        while !inFlightMask.compareExchange(expected: mask, desired: mask & ~bit) {
            mask = inFlightMask.load()
        }
    }

    func handleOutput(
        sourceFrameRefCon: UnsafeMutableRawPointer?,
        status: OSStatus,
        infoFlags: VTDecodeInfoFlags,
        imageBuffer: CVImageBuffer?
    ) {
        ThreadRole.videoDecode.enterThread()
        guard let sourceFrameRefCon else { return }
        let encoded = Int(bitPattern: sourceFrameRefCon)
        guard encoded >= 1, encoded <= Self.slotCount else { return }
        let meta = slots[encoded - 1]
        releaseMeta(sourceFrameRefCon)
        guard meta.generation == generationWord.load() else { return }
        guard status == noErr, !infoFlags.contains(.frameDropped), let pixelBuffer = imageBuffer else {
            completions.push(.failed(generation: meta.generation))
            onEventReady()
            return
        }
        let nowUs = MediaUdpSocket.monotonicNowUs()
        let decodeUs = nowUs >= meta.submittedAtUs ? Int(nowUs &- meta.submittedAtUs) : 0
        let decoded = ScreenDecodedFrame(
            pixelBuffer: pixelBuffer,
            frameNumber: meta.frameNumber,
            deliveredAtUs: nowUs,
            isHdr10: meta.isHdr10,
            isChroma444: meta.isChroma444
        )
        frameMailbox.publish(decoded)
        completions.push(
            .decoded(
                generation: meta.generation,
                frame: meta.frameNumber,
                completeAtUs: meta.completeAtUs,
                outputAtUs: nowUs,
                decodeUs: decodeUs,
                sendTimeUs: meta.sendTimeUs,
                captureAgeUs: meta.captureAgeUs,
                width: decoded.width,
                height: decoded.height
            )
        )
        onEventReady()
    }
}

let dishVtStaticOutputCallback: VTDecompressionOutputCallback = { refCon, sourceRefCon, status, flags, imageBuffer, _, _ in
    guard let refCon else { return }
    let ctx = Unmanaged<VideoCallbackContext>.fromOpaque(refCon).takeUnretainedValue()
    autoreleasepool {
        ctx.handleOutput(
            sourceFrameRefCon: sourceRefCon,
            status: status,
            infoFlags: flags,
            imageBuffer: imageBuffer
        )
    }
}

/// Inline value container for `VideoToolboxDecoder`'s `decodeQueue`-owned
/// decompression session, parameter sets, and Annex-B scratch state.
struct VideoDecoderSessionState {
    var formatDescription: CMVideoFormatDescription?
    var session: VTDecompressionSession?
    var sessionHdr10: Bool
    var sessionChroma444: Bool
    var cachedVps: [[UInt8]] = []
    var cachedSps: [[UInt8]] = []
    var cachedPps: [[UInt8]] = []
    var activeSessionGeneration: Int64 = 0
    var parsedAnnexB = ParsedAnnexBFrame()
}

/// Low-latency VideoToolbox H.264 / HEVC / AV1 (8-bit SDR, 10-bit P010 HDR10,
/// and YUV 4:4:4) decoder delivering `IOSurface`-backed `CVPixelBuffer`s
/// directly to `ScreenFrameMailbox` via a zero-alloc static C VT callback.
final class VideoToolboxDecoder: @unchecked Sendable {

    static let submissionRingCapacity = 16
    private static let submissionRingMask = submissionRingCapacity - 1

    let codec: ScreenVideoCodec
    let callbackContext: VideoCallbackContext
    private let decodeQueue = ThreadRole.videoDecode.queue(label: "dish.screen.videoDecode", qos: .userInteractive)
    private let decodeQueueKey = DispatchSpecificKey<UInt8>()
    private let wakeSource: DispatchSourceUserDataOr
    private let submissionSlabs: [FrameSlab]
    private let submissionMeta: UnsafeMutablePointer<VideoSubmissionMeta>
    private let submissionWriteIdx = AtomicWord.allocatePadded(0)
    private let submissionReadIdx = AtomicWord.allocatePadded(0)
    let invalidatedFlag = AtomicBool(false)
    let hardwareWord = AtomicBool(false)

    /// Owned EXCLUSIVELY by `decodeQueue` (`ThreadRole.videoDecode`).
    var vtState: VideoDecoderSessionState

    /// Pixel format requested from VideoToolbox for the active codec, dynamic range, and chroma.
    static func outputPixelFormat(
        codec: ScreenVideoCodec,
        isHdr10: Bool,
        isChroma444: Bool = false
    ) -> OSType {
        let supports10Bit = codec == .hevc || codec == .av1
        if isChroma444 {
            if supports10Bit, isHdr10 {
                return kCVPixelFormatType_444YpCbCr10BiPlanarVideoRange
            }
            return kCVPixelFormatType_444YpCbCr8BiPlanarVideoRange
        }
        if supports10Bit, isHdr10 {
            return kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange
        }
        return kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
    }

    init(
        codec: ScreenVideoCodec,
        initialHdr10: Bool = false,
        initialChroma444: Bool = false,
        frameMailbox: ScreenFrameMailbox,
        completions: DecodeCompletionRing,
        onEventReady: @escaping @Sendable () -> Void
    ) {
        self.codec = codec
        vtState = VideoDecoderSessionState(
            sessionHdr10: (codec == .hevc || codec == .av1) && initialHdr10,
            sessionChroma444: initialChroma444
        )
        callbackContext = VideoCallbackContext(
            frameMailbox: frameMailbox,
            completions: completions,
            onEventReady: onEventReady
        )
        submissionSlabs = (0 ..< Self.submissionRingCapacity).map { _ in FrameSlab(initialCapacity: 0) }
        submissionMeta = UnsafeMutablePointer<VideoSubmissionMeta>.allocate(capacity: Self.submissionRingCapacity)
        submissionMeta.initialize(repeating: VideoSubmissionMeta(), count: Self.submissionRingCapacity)
        wakeSource = DispatchSource.makeUserDataOrSource(queue: decodeQueue)
        decodeQueue.setSpecific(key: decodeQueueKey, value: 1)
        wakeSource.setEventHandler { [weak self] in
            self?.drainQueueOnDecodeThread()
        }
        wakeSource.resume()
    }

    deinit {
        invalidate()
        submissionMeta.deinitialize(count: Self.submissionRingCapacity)
        submissionMeta.deallocate()
        submissionWriteIdx.deallocatePadded()
        submissionReadIdx.deallocatePadded()
    }

    var isHardwareAccelerated: Bool {
        hardwareWord.get()
    }

    var currentGeneration: Int64 {
        callbackContext.generationWord.load()
    }

    /// Lock-free single-producer submit from a `FrameSlab` byte view into the
    /// preallocated SPSC slab ring owned on the consumer side by `decodeQueue`
    /// (`ThreadRole.videoDecode`). Zero locks, zero `Data` copies, zero per-frame
    /// closures, and `mediaReceive` never blocks on `VTDecompressionSessionCreate`.
    func submitDirect(
        frameNumber: UInt32,
        buffer: UnsafeRawBufferPointer,
        completeAtUs: UInt64,
        frameIntervalUs: UInt64 = 16667,
        sendTimeUs: UInt32 = 0,
        captureAgeUs: UInt32 = 0,
        isHdr10: Bool = false,
        isChroma444: Bool = false
    ) {
        guard !invalidatedFlag.get(), let srcBase = buffer.baseAddress, !buffer.isEmpty else { return }
        let generation = callbackContext.generationWord.load()
        let write = submissionWriteIdx.loadRelaxed()
        let read = submissionReadIdx.load()
        guard (write &- read) < Int64(Self.submissionRingCapacity) else {
            emitFailure(generation: generation)
            return
        }
        let slotIndex = Int(write) & Self.submissionRingMask
        let slab = submissionSlabs[slotIndex]
        slab.reserve(buffer.count)
        slab.pointer.update(from: srcBase.assumingMemoryBound(to: UInt8.self), count: buffer.count)
        submissionMeta[slotIndex] = VideoSubmissionMeta(
            byteCount: buffer.count,
            meta: VideoMetaSlot(
                generation: generation,
                frameNumber: frameNumber,
                completeAtUs: completeAtUs,
                frameIntervalUs: frameIntervalUs,
                submittedAtUs: MediaUdpSocket.monotonicNowUs(),
                sendTimeUs: sendTimeUs,
                captureAgeUs: captureAgeUs,
                isHdr10: (codec == .hevc || codec == .av1) && isHdr10,
                isChroma444: isChroma444
            )
        )
        submissionWriteIdx.store(write &+ 1)
        wakeSource.or(data: 1)
    }

    /// Submit one complete encoded frame (`Data`) through the lock-free SPSC slab ring.
    func submit(
        frameNumber: UInt32,
        data: Data,
        completeAtUs: UInt64,
        frameIntervalUs: UInt64 = 16667,
        sendTimeUs: UInt32 = 0,
        captureAgeUs: UInt32 = 0,
        isHdr10: Bool = false,
        isChroma444: Bool = false
    ) {
        data.withUnsafeBytes { raw in
            submitDirect(
                frameNumber: frameNumber,
                buffer: raw,
                completeAtUs: completeAtUs,
                frameIntervalUs: frameIntervalUs,
                sendTimeUs: sendTimeUs,
                captureAgeUs: captureAgeUs,
                isHdr10: isHdr10,
                isChroma444: isChroma444
            )
        }
    }

    /// Compatibility overload for tests submitting `[UInt8]`.
    func submit(
        frameNumber: UInt32,
        bytes: [UInt8],
        completeAtUs: UInt64,
        frameIntervalUs: UInt64 = 16667,
        sendTimeUs: UInt32 = 0,
        captureAgeUs: UInt32 = 0,
        isHdr10: Bool = false,
        isChroma444: Bool = false
    ) {
        bytes.withUnsafeBytes { raw in
            submitDirect(
                frameNumber: frameNumber,
                buffer: raw,
                completeAtUs: completeAtUs,
                frameIntervalUs: frameIntervalUs,
                sendTimeUs: sendTimeUs,
                captureAgeUs: captureAgeUs,
                isHdr10: isHdr10,
                isChroma444: isChroma444
            )
        }
    }

    func reset() {
        _ = callbackContext.generationWord.fetchAdd(1)
        wakeSource.or(data: 1)
    }

    func retire() {
        _ = callbackContext.generationWord.fetchAdd(1)
        invalidatedFlag.set(true)
        wakeSource.cancel()
        decodeQueue.async { [self] in
            teardownSession()
        }
    }

    func invalidate() {
        _ = callbackContext.generationWord.fetchAdd(1)
        invalidatedFlag.set(true)
        wakeSource.cancel()
        if DispatchQueue.getSpecific(key: decodeQueueKey) != nil {
            teardownSession()
        } else {
            decodeQueue.sync {
                teardownSession()
            }
        }
    }

    // MARK: - Decode Core (exclusively on `decodeQueue`)

    private func drainQueueOnDecodeThread() {
        syncSessionGeneration()
        if invalidatedFlag.get() {
            teardownSession()
            return
        }
        var read = submissionReadIdx.loadRelaxed()
        while true {
            let write = submissionWriteIdx.load()
            guard read < write else { break }
            while read < write {
                let slotIndex = Int(read) & Self.submissionRingMask
                let entry = submissionMeta[slotIndex]
                let slab = submissionSlabs[slotIndex]
                syncSessionGeneration()
                if !invalidatedFlag.get(), entry.meta.generation == vtState.activeSessionGeneration {
                    decodeBuffer(slab.bufferPointer(length: entry.byteCount), metadata: entry.meta)
                }
                read &+= 1
                submissionReadIdx.store(read)
            }
        }
    }

    private func syncSessionGeneration() {
        let currentGen = callbackContext.generationWord.load()
        if vtState.activeSessionGeneration != currentGen {
            teardownSession()
            vtState.activeSessionGeneration = currentGen
        }
    }
}
