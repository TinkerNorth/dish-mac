// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.
//
// CoreAudio HAL device-probing (preferred channel layout, never summing
// multi-stream interfaces, `APP-EDGE-07`) and HAL buffer frame-size save and
// restore on stop (`APP-EDGE-16`).

import AudioToolbox
import CoreAudio
import DishCore
import Foundation

/// Live macOS default audio output device snapshot surfaced to the Audio stream popover (D-110).
package struct ScreenOutputDeviceInfo: Equatable, Hashable, Sendable {
    package let name: String
    package let maxChannels: Int
    package let bufferFrames: Int

    package init(
        name: String = "",
        maxChannels: Int = ScreenMediaConstants.audioChannels,
        bufferFrames: Int = ScreenMediaConstants.audioFrameSamples
    ) {
        self.name = name
        self.maxChannels = maxChannels
        self.bufferFrames = bufferFrames
    }
}

extension ScreenAudioOutputUnit {

    /// Pure multi-stream channel resolution (`APP-EDGE-07`): prefers CoreAudio's
    /// preferred channel layout; otherwise reads ONLY the first active output stream
    /// (never summing multi-stream `mBuffers`).
    package static func resolveOutputChannels(
        preferredLayoutChannels: Int?,
        streamChannelCounts: [Int]
    ) -> Int {
        let raw = preferredLayoutChannels ?? streamChannelCounts.first(where: { $0 > 0 }) ?? ScreenMediaConstants.audioChannels
        if raw >= 8 {
            return 8
        }
        if raw >= 6 {
            return 6
        }
        return ScreenMediaConstants.audioChannels
    }

    /// Pure HAL buffer-restore predicate (`APP-EDGE-16`): restores the original HAL
    /// buffer size on `stop()` only if it still holds the value Dish applied.
    package static func bufferRestoreTarget(original: UInt32?, applied: UInt32?, current: UInt32?) -> UInt32? {
        guard let original, let applied, original != applied, current == nil || current == applied else {
            return nil
        }
        return original
    }

    /// Returns the default output device's display name, probed channel cap, and HAL buffer size.
    package static func currentOutputDeviceInfo() -> ScreenOutputDeviceInfo {
        guard let deviceId = defaultOutputDeviceId() else { return ScreenOutputDeviceInfo() }
        let name = deviceName(for: deviceId) ?? ""
        let channels = probeMaxOutputChannels(for: deviceId)
        let frames = Int(currentBufferFrameSize(for: deviceId) ?? targetBufferFrames)
        return ScreenOutputDeviceInfo(name: name, maxChannels: channels, bufferFrames: frames)
    }

    /// Probes the default CoreAudio output device's channel count (snapped to 2, 6, or 8).
    package static func probeMaxOutputChannels() -> Int {
        guard let deviceId = defaultOutputDeviceId() else { return ScreenMediaConstants.audioChannels }
        return probeMaxOutputChannels(for: deviceId)
    }

    func captureAndApplyLowLatencyBuffer() {
        guard let deviceId = Self.defaultOutputDeviceId() else { return }
        let original = Self.currentBufferFrameSize(for: deviceId)
        guard let applied = Self.configureLowLatencyHardwareBuffer(deviceId: deviceId, targetFrames: Self.targetBufferFrames) else {
            return
        }
        if let original, original != applied {
            savedBufferDeviceId = deviceId
            savedOriginalBufferFrames = original
            appliedBufferFrames = applied
        }
    }

    func restoreHardwareBufferIfNeeded() {
        let deviceId = savedBufferDeviceId
        let original = savedOriginalBufferFrames
        let applied = appliedBufferFrames
        savedBufferDeviceId = AudioDeviceID(kAudioObjectUnknown)
        savedOriginalBufferFrames = nil
        appliedBufferFrames = nil
        guard deviceId != AudioDeviceID(kAudioObjectUnknown) else { return }
        let current = Self.currentBufferFrameSize(for: deviceId)
        guard let target = Self.bufferRestoreTarget(original: original, applied: applied, current: current) else { return }
        _ = Self.configureLowLatencyHardwareBuffer(deviceId: deviceId, targetFrames: target)
    }

    /// Requests a 5 ms (240 frames @ 48 kHz) HAL IO buffer size on the given (or default)
    /// output device, clamped to the device's advertised safe frame-size range.
    @discardableResult
    static func configureLowLatencyHardwareBuffer(
        deviceId explicitDeviceId: AudioDeviceID? = nil,
        targetFrames: UInt32 = targetBufferFrames
    ) -> UInt32? {
        guard let deviceId = explicitDeviceId ?? defaultOutputDeviceId() else { return nil }
        var range = AudioValueRange(mMinimum: Double(targetFrames), mMaximum: Double(targetFrames))
        var rangeSize = UInt32(MemoryLayout<AudioValueRange>.size)
        var rangeAddr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyBufferFrameSizeRange,
            mScope: kAudioObjectPropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
        var clamped = targetFrames
        if AudioObjectGetPropertyData(deviceId, &rangeAddr, 0, nil, &rangeSize, &range) == noErr,
           range.mMinimum > 0, range.mMaximum >= range.mMinimum
        {
            let bounded = min(max(Double(targetFrames), range.mMinimum), range.mMaximum)
            clamped = UInt32(bounded.rounded())
        }
        var bufAddr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyBufferFrameSize,
            mScope: kAudioObjectPropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
        let status = AudioObjectSetPropertyData(
            deviceId,
            &bufAddr,
            0,
            nil,
            UInt32(MemoryLayout<UInt32>.size),
            &clamped
        )
        return status == noErr ? clamped : nil
    }

    private static func probeMaxOutputChannels(for deviceId: AudioDeviceID) -> Int {
        let preferred = preferredLayoutChannelCount(for: deviceId)
        let streams = outputStreamChannelCounts(for: deviceId)
        return resolveOutputChannels(preferredLayoutChannels: preferred, streamChannelCounts: streams)
    }

    private static func defaultOutputDeviceId() -> AudioDeviceID? {
        var deviceId = AudioDeviceID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        var defaultAddr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &defaultAddr, 0, nil, &size, &deviceId) == noErr,
              deviceId != AudioDeviceID(kAudioObjectUnknown) else { return nil }
        return deviceId
    }

    private static func preferredLayoutChannelCount(for deviceId: AudioDeviceID) -> Int? {
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyPreferredChannelLayout,
            mScope: kAudioObjectPropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
        var dataSize: UInt32 = 0
        guard AudioObjectHasProperty(deviceId, &addr),
              AudioObjectGetPropertyDataSize(deviceId, &addr, 0, nil, &dataSize) == noErr,
              dataSize >= UInt32(MemoryLayout<AudioChannelLayout>.size) else { return nil }
        let raw = UnsafeMutableRawPointer.allocate(byteCount: Int(dataSize), alignment: MemoryLayout<AudioChannelLayout>.alignment)
        defer { raw.deallocate() }
        guard AudioObjectGetPropertyData(deviceId, &addr, 0, nil, &dataSize, raw) == noErr else { return nil }
        let layout = raw.assumingMemoryBound(to: AudioChannelLayout.self).pointee
        if layout.mChannelLayoutTag == kAudioChannelLayoutTag_UseChannelDescriptions {
            return layout.mNumberChannelDescriptions > 0 ? Int(layout.mNumberChannelDescriptions) : nil
        }
        if layout.mChannelLayoutTag == kAudioChannelLayoutTag_UseChannelBitmap {
            let count = layout.mChannelBitmap.rawValue.nonzeroBitCount
            return count > 0 ? count : nil
        }
        let taggedCount = Int(AudioChannelLayoutTag_GetNumberOfChannels(layout.mChannelLayoutTag))
        return taggedCount > 0 ? taggedCount : nil
    }

    private static func outputStreamChannelCounts(for deviceId: AudioDeviceID) -> [Int] {
        var streamAddr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyStreamConfiguration,
            mScope: kAudioObjectPropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
        var dataSize: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(deviceId, &streamAddr, 0, nil, &dataSize) == noErr,
              dataSize >= UInt32(MemoryLayout<AudioBufferList>.size) else { return [] }
        let raw = UnsafeMutableRawPointer.allocate(byteCount: Int(dataSize), alignment: MemoryLayout<AudioBufferList>.alignment)
        defer { raw.deallocate() }
        guard AudioObjectGetPropertyData(deviceId, &streamAddr, 0, nil, &dataSize, raw) == noErr else { return [] }
        let buffers = UnsafeMutableAudioBufferListPointer(raw.assumingMemoryBound(to: AudioBufferList.self))
        return buffers.map { Int($0.mNumberChannels) }
    }

    private static func deviceName(for deviceId: AudioDeviceID) -> String? {
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyDeviceNameCFString,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var cfName: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(deviceId, &addr, 0, nil, &size, &cfName) == noErr,
              let resolved = cfName?.takeUnretainedValue() else { return nil }
        return resolved as String
    }

    private static func currentBufferFrameSize(for deviceId: AudioDeviceID) -> UInt32? {
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyBufferFrameSize,
            mScope: kAudioObjectPropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
        var frames: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        guard AudioObjectGetPropertyData(deviceId, &addr, 0, nil, &size, &frames) == noErr, frames > 0 else { return nil }
        return frames
    }
}
