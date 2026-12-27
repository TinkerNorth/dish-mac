// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import CoreMedia
import CoreVideo
import Foundation
import VideoToolbox

// MARK: - VideoToolbox Session Lifecycle

extension VideoToolboxDecoder {

    func applyNewFormatDescription(_ format: CMVideoFormatDescription) {
        if let current = session, VTDecompressionSessionCanAcceptFormatDescription(current, formatDescription: format) {
            formatDescription = format
            return
        }
        teardownSession()
        formatDescription = format
    }

    func ensureSession(for format: CMVideoFormatDescription) -> VTDecompressionSession? {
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
        let pixelFormat = Self.outputPixelFormat(codec: codec, isHdr10: sessionHdr10, isChroma444: sessionChroma444)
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
        if let existing = session {
            VTDecompressionSessionWaitForAsynchronousFrames(existing)
            VTDecompressionSessionInvalidate(existing)
            session = nil
        }
        callbackContext.clearInFlightAfterDrain()
        formatDescription = nil
        cachedVps.removeAll(keepingCapacity: false)
        cachedSps.removeAll(keepingCapacity: false)
        cachedPps.removeAll(keepingCapacity: false)
        hardwareWord.set(false)
    }

    func emitFailure(generation: Int64) {
        callbackContext.completions.push(.failed(generation: generation))
        callbackContext.onEventReady()
    }
}
