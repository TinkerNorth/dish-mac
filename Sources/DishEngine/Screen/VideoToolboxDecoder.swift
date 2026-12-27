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
    var submittedAtUs: UInt64 = 0
    var sendTimeUs: UInt32 = 0
    var captureAgeUs: UInt32 = 0
    var isHdr10 = false
    var isChroma444 = false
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

/// Low-latency VideoToolbox H.264 / HEVC / AV1 (8-bit SDR, 10-bit P010 HDR10,
/// and YUV 4:4:4) decoder delivering `IOSurface`-backed `CVPixelBuffer`s
/// directly to `ScreenFrameMailbox` via a zero-alloc static C VT callback.
final class VideoToolboxDecoder: @unchecked Sendable {

    let codec: ScreenVideoCodec
    let callbackContext: VideoCallbackContext
    private let decodeQueue = ThreadRole.videoDecode.queue(label: "dish.screen.videoDecode", qos: .userInteractive)
    private let decodeQueueKey = DispatchSpecificKey<UInt8>()
    let hardwareWord = AtomicBool(false)

    // Owned exclusively by the active submission thread (`decodeQueue` or direct caller).
    var formatDescription: CMVideoFormatDescription?
    var session: VTDecompressionSession?
    var sessionHdr10: Bool
    var sessionChroma444: Bool
    var cachedVps: [[UInt8]] = []
    var cachedSps: [[UInt8]] = []
    var cachedPps: [[UInt8]] = []
    private var invalidated = false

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
        sessionHdr10 = (codec == .hevc || codec == .av1) && initialHdr10
        sessionChroma444 = initialChroma444
        callbackContext = VideoCallbackContext(
            frameMailbox: frameMailbox,
            completions: completions,
            onEventReady: onEventReady
        )
        decodeQueue.setSpecific(key: decodeQueueKey, value: 1)
    }

    deinit {
        invalidate()
    }

    var isHardwareAccelerated: Bool {
        hardwareWord.get()
    }

    var currentGeneration: Int64 {
        callbackContext.generationWord.load()
    }

    /// Direct zero-copy submit from a `FrameSlab` byte view (called synchronously
    /// from `mediaReceive` so steady-state P-frames avoid the extra `decodeQueue.async`
    /// thread hop and zero-copy slab allocation).
    func submitDirect(
        frameNumber: UInt32,
        buffer: UnsafeRawBufferPointer,
        completeAtUs: UInt64,
        sendTimeUs: UInt32 = 0,
        captureAgeUs: UInt32 = 0,
        isHdr10: Bool = false,
        isChroma444: Bool = false
    ) {
        let meta = VideoMetaSlot(
            generation: callbackContext.generationWord.load(),
            frameNumber: frameNumber,
            completeAtUs: completeAtUs,
            submittedAtUs: MediaUdpSocket.monotonicNowUs(),
            sendTimeUs: sendTimeUs,
            captureAgeUs: captureAgeUs,
            isHdr10: (codec == .hevc || codec == .av1) && isHdr10,
            isChroma444: isChroma444
        )
        decodeBuffer(buffer, metadata: meta)
    }

    /// Submit one complete encoded frame (`Data`) asynchronously on `decodeQueue`.
    func submit(
        frameNumber: UInt32,
        data: Data,
        completeAtUs: UInt64,
        sendTimeUs: UInt32 = 0,
        captureAgeUs: UInt32 = 0,
        isHdr10: Bool = false,
        isChroma444: Bool = false
    ) {
        let meta = VideoMetaSlot(
            generation: callbackContext.generationWord.load(),
            frameNumber: frameNumber,
            completeAtUs: completeAtUs,
            submittedAtUs: MediaUdpSocket.monotonicNowUs(),
            sendTimeUs: sendTimeUs,
            captureAgeUs: captureAgeUs,
            isHdr10: (codec == .hevc || codec == .av1) && isHdr10,
            isChroma444: isChroma444
        )
        decodeQueue.async { [weak self] in
            data.withUnsafeBytes { raw in
                self?.decodeBuffer(raw, metadata: meta)
            }
        }
    }

    /// Compatibility overload for tests submitting `[UInt8]`.
    func submit(
        frameNumber: UInt32,
        bytes: [UInt8],
        completeAtUs: UInt64,
        sendTimeUs: UInt32 = 0,
        captureAgeUs: UInt32 = 0,
        isHdr10: Bool = false,
        isChroma444: Bool = false
    ) {
        submit(
            frameNumber: frameNumber,
            data: Data(bytes),
            completeAtUs: completeAtUs,
            sendTimeUs: sendTimeUs,
            captureAgeUs: captureAgeUs,
            isHdr10: isHdr10,
            isChroma444: isChroma444
        )
    }

    func reset() {
        _ = callbackContext.generationWord.fetchAdd(1)
        decodeQueue.async { [weak self] in
            self?.teardownSession()
        }
    }

    func retire() {
        _ = callbackContext.generationWord.fetchAdd(1)
        decodeQueue.async { [self] in
            invalidated = true
            teardownSession()
        }
    }

    func invalidate() {
        _ = callbackContext.generationWord.fetchAdd(1)
        let cleanup = {
            self.invalidated = true
            self.teardownSession()
        }
        if DispatchQueue.getSpecific(key: decodeQueueKey) != nil {
            cleanup()
        } else {
            decodeQueue.sync(execute: cleanup)
        }
    }

    // MARK: - Decode Core

    private func decodeBuffer(_ raw: UnsafeRawBufferPointer, metadata: VideoMetaSlot) {
        autoreleasepool {
            guard !invalidated, metadata.generation == callbackContext.generationWord.load() else { return }
            if metadata.isHdr10 != sessionHdr10 || metadata.isChroma444 != sessionChroma444 {
                teardownSession()
                sessionHdr10 = metadata.isHdr10
                sessionChroma444 = metadata.isChroma444
            }
            guard let sampleBuffer = buildSampleBuffer(from: raw, metadata: metadata) else {
                return
            }
            guard let format = formatDescription,
                  let session = ensureSession(for: format),
                  let frameRef = callbackContext.storeMeta(metadata) else
            {
                emitFailure(generation: metadata.generation)
                return
            }
            var infoFlags = VTDecodeInfoFlags()
            let decodeFlags: VTDecodeFrameFlags = [
                ._EnableAsynchronousDecompression,
                ._1xRealTimePlayback
            ]
            let status = VTDecompressionSessionDecodeFrame(
                session,
                sampleBuffer: sampleBuffer,
                flags: decodeFlags,
                frameRefcon: frameRef,
                infoFlagsOut: &infoFlags
            )
            if status != noErr {
                callbackContext.releaseMeta(frameRef)
                teardownSession()
                emitFailure(generation: metadata.generation)
            }
        }
    }

    private func buildSampleBuffer(from raw: UnsafeRawBufferPointer, metadata: VideoMetaSlot) -> CMSampleBuffer? {
        if codec == .av1 {
            if let av1Format = SpsVuiValidator.makeAv1FormatDescription(from: raw) {
                applyNewFormatDescription(av1Format)
            }
            guard let format = formatDescription else { return nil }
            return AnnexBParser.makeRawSampleBuffer(from: raw, format: format, frameNumber: metadata.frameNumber)
        }
        let parsed = AnnexBParser.parse(raw, codec: codec)
        updateParameterSets(from: parsed)
        guard let format = formatDescription else {
            if !parsed.vclNals.isEmpty {
                emitFailure(generation: metadata.generation)
            }
            return nil
        }
        guard let sampleBuffer = AnnexBParser.makeSampleBuffer(
            from: raw,
            vclNals: parsed.vclNals,
            format: format,
            frameNumber: metadata.frameNumber
        ) else {
            emitFailure(generation: metadata.generation)
            return nil
        }
        return sampleBuffer
    }

    private func updateParameterSets(from parsed: ParsedAnnexBFrame) {
        switch codec {
        case .h264:
            guard parsed.hasH264ParameterSets else { return }
            let patchedSps = parsed.sps.map(SpsVuiValidator.ensureH264ZeroReorder)
            let changed = patchedSps != cachedSps || parsed.pps != cachedPps
            guard changed || formatDescription == nil,
                  let format = AnnexBParser.makeH264FormatDescription(sps: patchedSps, pps: parsed.pps) else { return }
            cachedSps = patchedSps
            cachedPps = parsed.pps
            applyNewFormatDescription(format)
        case .hevc:
            guard parsed.hasHevcParameterSets else { return }
            let changed = parsed.vps != cachedVps || parsed.sps != cachedSps || parsed.pps != cachedPps
            guard changed || formatDescription == nil,
                  let format = AnnexBParser.makeHevcFormatDescription(
                      vps: parsed.vps,
                      sps: parsed.sps,
                      pps: parsed.pps
                  ) else { return }
            cachedVps = parsed.vps
            cachedSps = parsed.sps
            cachedPps = parsed.pps
            applyNewFormatDescription(format)
        case .av1, .pyrowave:
            break
        }
    }
}
