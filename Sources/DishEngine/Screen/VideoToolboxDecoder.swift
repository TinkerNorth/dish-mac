// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.
//
// VideoToolbox H.264 / HEVC decoder for the protocol-6 media lane:
// RealTime hardware-preferred decode with automatic Apple software fallback
// (covering Apple Silicon, Intel/AMD Macs, and VMs), zero-copy IOSurface-backed
// NV12 (`kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange`) output into
// `ScreenFrameMailbox`, and lock-free completion reporting.

import CoreMedia
import CoreVideo
import DishCore
import Foundation
import VideoToolbox

private struct FrameDecodeMetadata: Sendable {
    let frameNumber: UInt32
    let completeAtUs: UInt64
    let submittedAtUs: UInt64
    let sendTimeUs: UInt32
    let captureAgeUs: UInt32
    let isHdr10: Bool
    let generation: Int64
}

/// Decodes Annex B H.264 / HEVC (8-bit SDR & 10-bit HEVC Main10 HDR10) frames
/// on `ThreadRole.videoDecode`, delivering `IOSurface`-backed NV12 (`420v`) or
/// P010 (`x420`) `CVPixelBuffer`s directly to `ScreenFrameMailbox`.
final class VideoToolboxDecoder: @unchecked Sendable {

    private let codec: ScreenVideoCodec
    private let frameMailbox: ScreenFrameMailbox
    private let completions: DecodeCompletionRing
    private let onEventReady: @Sendable () -> Void
    private let decodeQueue = ThreadRole.videoDecode.queue(label: "dish.screen.videoDecode", qos: .userInteractive)
    private let decodeQueueKey = DispatchSpecificKey<UInt8>()
    private let generationWord = AtomicWord.allocate(0)
    private let hardwareWord = AtomicBool(false)

    // Owned exclusively by `decodeQueue`.
    private var formatDescription: CMVideoFormatDescription?
    private var session: VTDecompressionSession?
    private var sessionHdr10: Bool
    private var cachedVps: [[UInt8]] = []
    private var cachedSps: [[UInt8]] = []
    private var cachedPps: [[UInt8]] = []
    private var invalidated = false

    /// Pixel format requested from VideoToolbox for the active codec and dynamic range.
    static func outputPixelFormat(codec: ScreenVideoCodec, isHdr10: Bool) -> OSType {
        if codec == .hevc, isHdr10 {
            return kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange
        }
        return kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
    }

    init(
        codec: ScreenVideoCodec,
        initialHdr10: Bool = false,
        frameMailbox: ScreenFrameMailbox,
        completions: DecodeCompletionRing,
        onEventReady: @escaping @Sendable () -> Void
    ) {
        self.codec = codec
        sessionHdr10 = codec == .hevc && initialHdr10
        self.frameMailbox = frameMailbox
        self.completions = completions
        self.onEventReady = onEventReady
        decodeQueue.setSpecific(key: decodeQueueKey, value: 1)
    }

    deinit {
        invalidate()
        generationWord.deallocate()
    }

    /// True when the active `VTDecompressionSession` engaged hardware decode.
    var isHardwareAccelerated: Bool {
        hardwareWord.get()
    }

    /// Current decoder session generation (bumped on every `reset()` / `invalidate()`).
    var currentGeneration: Int64 {
        generationWord.load()
    }

    /// Submit one complete Annex B frame (`Data`, zero intermediate `[UInt8]` copy)
    /// for asynchronous decode.
    func submit(
        frameNumber: UInt32,
        data: Data,
        completeAtUs: UInt64,
        sendTimeUs: UInt32 = 0,
        captureAgeUs: UInt32 = 0,
        isHdr10: Bool = false
    ) {
        let meta = FrameDecodeMetadata(
            frameNumber: frameNumber,
            completeAtUs: completeAtUs,
            submittedAtUs: MediaUdpSocket.monotonicNowUs(),
            sendTimeUs: sendTimeUs,
            captureAgeUs: captureAgeUs,
            isHdr10: codec == .hevc && isHdr10,
            generation: generationWord.load()
        )
        decodeQueue.async { [weak self] in
            self?.decodeOnQueue(data: data, metadata: meta)
        }
    }

    /// Compatibility overload for tests submitting `[UInt8]`.
    func submit(
        frameNumber: UInt32,
        bytes: [UInt8],
        completeAtUs: UInt64,
        sendTimeUs: UInt32 = 0,
        captureAgeUs: UInt32 = 0,
        isHdr10: Bool = false
    ) {
        submit(
            frameNumber: frameNumber,
            data: Data(bytes),
            completeAtUs: completeAtUs,
            sendTimeUs: sendTimeUs,
            captureAgeUs: captureAgeUs,
            isHdr10: isHdr10
        )
    }

    /// Reset the decoder session (e.g. after a 2 s stall per contract Rule 7 or
    /// decode error) so the next keyframe builds a clean session.
    func reset() {
        _ = generationWord.fetchAdd(1)
        decodeQueue.async { [weak self] in
            self?.teardownSessionOnQueue()
        }
    }

    /// Non-blocking retirement for live track switches on `ThreadRole.mediaReceive`:
    /// bumps generation immediately and tears down VideoToolbox asynchronously on
    /// `decodeQueue` without blocking the media loop.
    func retire() {
        _ = generationWord.fetchAdd(1)
        decodeQueue.async { [self] in
            invalidated = true
            teardownSessionOnQueue()
        }
    }

    /// Permanently invalidate the decoder synchronously (used on cold session teardown).
    func invalidate() {
        _ = generationWord.fetchAdd(1)
        let cleanup = {
            self.invalidated = true
            self.teardownSessionOnQueue()
        }
        if DispatchQueue.getSpecific(key: decodeQueueKey) != nil {
            cleanup()
        } else {
            decodeQueue.sync(execute: cleanup)
        }
    }

    // MARK: - Decode queue

    private func decodeOnQueue(data: Data, metadata: FrameDecodeMetadata) {
        autoreleasepool {
            guard !invalidated, metadata.generation == generationWord.load() else { return }
            if metadata.isHdr10 != sessionHdr10 {
                teardownSessionOnQueue()
                sessionHdr10 = metadata.isHdr10
            }
            let parsed = AnnexBParser.parse(data, codec: codec)
            updateParameterSets(from: parsed)

            guard let format = formatDescription, let session = ensureSession(for: format) else {
                // Parameter sets not yet received (non-keyframe before first keyframe).
                if !parsed.vclNals.isEmpty {
                    emitFailure(generation: metadata.generation)
                }
                return
            }

            guard let sampleBuffer = AnnexBParser.makeSampleBuffer(
                from: data,
                vclNals: parsed.vclNals,
                format: format,
                frameNumber: metadata.frameNumber
            ) else {
                emitFailure(generation: metadata.generation)
                return
            }

            var infoFlags = VTDecodeInfoFlags()
            let decodeFlags: VTDecodeFrameFlags = [._EnableAsynchronousDecompression]
            let status = VTDecompressionSessionDecodeFrame(
                session,
                sampleBuffer: sampleBuffer,
                flags: decodeFlags,
                infoFlagsOut: &infoFlags
            ) { [weak self] outputStatus, flags, imageBuffer, _, _ in
                self?.handleOutput(
                    metadata: metadata,
                    status: outputStatus,
                    infoFlags: flags,
                    imageBuffer: imageBuffer
                )
            }
            if status != noErr {
                teardownSessionOnQueue()
                emitFailure(generation: metadata.generation)
            }
        }
    }

    private func updateParameterSets(from parsed: ParsedAnnexBFrame) {
        switch codec {
        case .h264:
            guard parsed.hasH264ParameterSets else { return }
            let changed = parsed.sps != cachedSps || parsed.pps != cachedPps
            guard changed || formatDescription == nil,
                  let format = AnnexBParser.makeH264FormatDescription(sps: parsed.sps, pps: parsed.pps) else { return }
            cachedSps = parsed.sps
            cachedPps = parsed.pps
            applyNewFormatDescription(format)
        case .hevc:
            guard parsed.hasHevcParameterSets else { return }
            let changed = parsed.vps != cachedVps || parsed.sps != cachedSps || parsed.pps != cachedPps
            guard changed || formatDescription == nil, let format = AnnexBParser.makeHevcFormatDescription(
                vps: parsed.vps,
                sps: parsed.sps,
                pps: parsed.pps
            ) else { return }
            cachedVps = parsed.vps
            cachedSps = parsed.sps
            cachedPps = parsed.pps
            applyNewFormatDescription(format)
        }
    }

    private func applyNewFormatDescription(_ format: CMVideoFormatDescription) {
        if let current = session, VTDecompressionSessionCanAcceptFormatDescription(current, formatDescription: format) {
            formatDescription = format
            return
        }
        teardownSessionOnQueue()
        formatDescription = format
    }

    private func ensureSession(for format: CMVideoFormatDescription) -> VTDecompressionSession? {
        if let existing = session {
            return existing
        }
        if let hwSession = createSession(format: format, enableHardware: true) {
            session = hwSession
            hardwareWord.set(readHardwareActive(hwSession))
            return hwSession
        }
        if let swSession = createSession(format: format, enableHardware: false) {
            session = swSession
            hardwareWord.set(false)
            return swSession
        }
        return nil
    }

    private func createSession(format: CMVideoFormatDescription, enableHardware: Bool) -> VTDecompressionSession? {
        let pixelFormat = Self.outputPixelFormat(codec: codec, isHdr10: sessionHdr10)
        let decoderSpec: [CFString: Any] = [
            kVTVideoDecoderSpecification_EnableHardwareAcceleratedVideoDecoder: enableHardware,
            kVTVideoDecoderSpecification_RequireHardwareAcceleratedVideoDecoder: false
        ]
        let imageBufferAttrs: [CFString: Any] = [
            kCVPixelBufferPixelFormatTypeKey: pixelFormat,
            kCVPixelBufferMetalCompatibilityKey: true,
            kCVPixelBufferIOSurfacePropertiesKey: [:] as [CFString: Any]
        ]
        var created: VTDecompressionSession?
        let status = VTDecompressionSessionCreate(
            allocator: kCFAllocatorDefault,
            formatDescription: format,
            decoderSpecification: decoderSpec as CFDictionary,
            imageBufferAttributes: imageBufferAttrs as CFDictionary,
            outputCallback: nil,
            decompressionSessionOut: &created
        )
        guard status == noErr, let created else { return nil }
        VTSessionSetProperty(created, key: kVTDecompressionPropertyKey_RealTime, value: kCFBooleanTrue)
        VTSessionSetProperty(created, key: kVTDecompressionPropertyKey_MaximizePowerEfficiency, value: kCFBooleanFalse)
        return created
    }

    private func readHardwareActive(_ session: VTDecompressionSession) -> Bool {
        var rawPtr: UnsafeMutableRawPointer?
        let status = VTSessionCopyProperty(
            session,
            key: kVTDecompressionPropertyKey_UsingHardwareAcceleratedVideoDecoder,
            allocator: kCFAllocatorDefault,
            valueOut: &rawPtr
        )
        guard status == noErr, let rawPtr else { return false }
        let cfValue = Unmanaged<CFTypeRef>.fromOpaque(rawPtr).takeRetainedValue()
        return CFEqual(cfValue, kCFBooleanTrue)
    }

    private func teardownSessionOnQueue() {
        if let existing = session {
            VTDecompressionSessionWaitForAsynchronousFrames(existing)
            VTDecompressionSessionInvalidate(existing)
            session = nil
        }
        formatDescription = nil
        cachedVps.removeAll(keepingCapacity: false)
        cachedSps.removeAll(keepingCapacity: false)
        cachedPps.removeAll(keepingCapacity: false)
        hardwareWord.set(false)
    }

    private func emitFailure(generation: Int64) {
        completions.push(.failed(generation: generation))
        onEventReady()
    }

    private func handleOutput(
        metadata: FrameDecodeMetadata,
        status: OSStatus,
        infoFlags: VTDecodeInfoFlags,
        imageBuffer: CVImageBuffer?
    ) {
        autoreleasepool {
            guard metadata.generation == generationWord.load() else { return }
            guard status == noErr, !infoFlags.contains(.frameDropped), let pixelBuffer = imageBuffer else {
                emitFailure(generation: metadata.generation)
                return
            }
            let nowUs = MediaUdpSocket.monotonicNowUs()
            let decodeUs = nowUs >= metadata.submittedAtUs ? Int(nowUs &- metadata.submittedAtUs) : 0
            let decoded = ScreenDecodedFrame(
                pixelBuffer: pixelBuffer,
                frameNumber: metadata.frameNumber,
                deliveredAtUs: nowUs,
                isHdr10: metadata.isHdr10
            )
            frameMailbox.publish(decoded)
            completions.push(
                .decoded(
                    generation: metadata.generation,
                    frame: metadata.frameNumber,
                    completeAtUs: metadata.completeAtUs,
                    outputAtUs: nowUs,
                    decodeUs: decodeUs,
                    sendTimeUs: metadata.sendTimeUs,
                    captureAgeUs: metadata.captureAgeUs,
                    width: decoded.width,
                    height: decoded.height
                )
            )
            onEventReady()
        }
    }
}
