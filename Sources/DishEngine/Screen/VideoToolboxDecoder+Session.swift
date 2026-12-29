// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import CoreMedia
import CoreVideo
import Foundation
import VideoToolbox

// MARK: - VideoToolbox Session Lifecycle

extension VideoToolboxDecoder {

    func applyNewFormatDescription(_ format: CMVideoFormatDescription) {
        if let current = vtState.session, VTDecompressionSessionCanAcceptFormatDescription(current, formatDescription: format) {
            vtState.formatDescription = format
            return
        }
        teardownSession()
        vtState.formatDescription = format
    }

    func ensureSession(for format: CMVideoFormatDescription) -> VTDecompressionSession? {
        if let existing = vtState.session {
            return existing
        }
        if let hwSession = createSession(format: format, enableHardware: true) {
            vtState.session = hwSession
            hardwareWord.set(readHardwareActive(hwSession))
            return hwSession
        }
        if let swSession = createSession(format: format, enableHardware: false) {
            vtState.session = swSession
            hardwareWord.set(false)
            return swSession
        }
        return nil
    }

    private func createSession(format: CMVideoFormatDescription, enableHardware: Bool) -> VTDecompressionSession? {
        let pixelFormat = Self.outputPixelFormat(codec: codec, isHdr10: vtState.sessionHdr10, isChroma444: vtState.sessionChroma444)
        let decoderSpec: [CFString: Any] = [
            kVTVideoDecoderSpecification_EnableHardwareAcceleratedVideoDecoder: enableHardware,
            kVTVideoDecoderSpecification_RequireHardwareAcceleratedVideoDecoder: false
        ]
        let imageBufferAttrs: [CFString: Any] = [
            kCVPixelBufferPixelFormatTypeKey: pixelFormat,
            kCVPixelBufferMetalCompatibilityKey: true,
            kCVPixelBufferIOSurfacePropertiesKey: [:] as [CFString: Any]
        ]
        var callbackRecord = VTDecompressionOutputCallbackRecord(
            decompressionOutputCallback: dishVtStaticOutputCallback,
            decompressionOutputRefCon: Unmanaged.passUnretained(callbackContext).toOpaque()
        )
        var created: VTDecompressionSession?
        let status = VTDecompressionSessionCreate(
            allocator: kCFAllocatorDefault,
            formatDescription: format,
            decoderSpecification: decoderSpec as CFDictionary,
            imageBufferAttributes: imageBufferAttrs as CFDictionary,
            outputCallback: &callbackRecord,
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

    func teardownSession() {
        if let existing = vtState.session {
            VTDecompressionSessionWaitForAsynchronousFrames(existing)
            VTDecompressionSessionInvalidate(existing)
            vtState.session = nil
        }
        callbackContext.clearInFlightAfterDrain()
        vtState.formatDescription = nil
        vtState.cachedVps.removeAll(keepingCapacity: false)
        vtState.cachedSps.removeAll(keepingCapacity: false)
        vtState.cachedPps.removeAll(keepingCapacity: false)
        hardwareWord.set(false)
    }

    func emitFailure(generation: Int64) {
        callbackContext.completions.push(.failed(generation: generation))
        callbackContext.onEventReady()
    }

    func decodeBuffer(_ raw: UnsafeRawBufferPointer, metadata: VideoMetaSlot) {
        autoreleasepool {
            guard !invalidatedFlag.get(), metadata.generation == callbackContext.generationWord.load() else { return }
            if metadata.isHdr10 != vtState.sessionHdr10 || metadata.isChroma444 != vtState.sessionChroma444 {
                teardownSession()
                vtState.sessionHdr10 = metadata.isHdr10
                vtState.sessionChroma444 = metadata.isChroma444
            }
            guard let sampleBuffer = buildSampleBuffer(from: raw, metadata: metadata) else {
                return
            }
            guard let format = vtState.formatDescription,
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
        let ptsUs = Int64(clamping: metadata.completeAtUs)
        let durationUs = Int64(clamping: max(1, metadata.frameIntervalUs))
        if codec == .av1 {
            if let av1Format = SpsVuiValidator.makeAv1FormatDescription(from: raw) {
                applyNewFormatDescription(av1Format)
            }
            guard let format = vtState.formatDescription else { return nil }
            return AnnexBParser.makeRawSampleBuffer(
                from: raw,
                format: format,
                frameNumber: metadata.frameNumber,
                presentationTimeUs: ptsUs,
                frameIntervalUs: durationUs
            )
        }
        AnnexBParser.parse(raw, codec: codec, into: &vtState.parsedAnnexB)
        updateParameterSets(from: vtState.parsedAnnexB)
        guard let format = vtState.formatDescription else {
            if !vtState.parsedAnnexB.vclNals.isEmpty {
                emitFailure(generation: metadata.generation)
            }
            return nil
        }
        guard let sampleBuffer = AnnexBParser.makeSampleBuffer(
            from: raw,
            vclNals: vtState.parsedAnnexB.vclNals,
            format: format,
            frameNumber: metadata.frameNumber,
            presentationTimeUs: ptsUs,
            frameIntervalUs: durationUs
        ) else
        {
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
            let changed = patchedSps != vtState.cachedSps || parsed.pps != vtState.cachedPps
            guard changed || vtState.formatDescription == nil,
                  let format = AnnexBParser.makeH264FormatDescription(sps: patchedSps, pps: parsed.pps) else { return }
            vtState.cachedSps = patchedSps
            vtState.cachedPps = parsed.pps
            applyNewFormatDescription(format)
        case .hevc:
            guard parsed.hasHevcParameterSets else { return }
            let patchedSps = parsed.sps.map(SpsVuiValidator.ensureHevcZeroReorder)
            let changed = parsed.vps != vtState.cachedVps || patchedSps != vtState.cachedSps || parsed.pps != vtState.cachedPps
            guard changed || vtState.formatDescription == nil,
                  let format = AnnexBParser.makeHevcFormatDescription(
                      vps: parsed.vps,
                      sps: patchedSps,
                      pps: parsed.pps
                  ) else
            {
                return
            }
            vtState.cachedVps = parsed.vps
            vtState.cachedSps = patchedSps
            vtState.cachedPps = parsed.pps
            applyNewFormatDescription(format)
        case .av1, .pyrowave:
            break
        }
    }
}
