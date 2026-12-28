// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.
//
// macOS `kAudioUnitSubType_DefaultOutput` AudioUnit at 48 kHz Float32 PCM
// (2.0 stereo, 5.1, or 7.1 surround): explicitly configures HAL
// `kAudioDevicePropertyBufferFrameSize = 240` (5 ms) and pulls directly from
// POD C `DishAudioRing` with ZERO Swift ARC, ZERO closures, and ZERO
// `swift_beginAccess` inside the CoreAudio RT callback.

import AudioToolbox
import CoreAudio
import DishAtomics
import DishCore
import Foundation

/// Seam for `ScreenAudioPlayer` so tests can pump render callbacks without audio hardware.
protocol ScreenAudioOutputPort: AnyObject {
    func start() -> Bool
    func stop()
}

typealias ScreenAudioOutputFactory = (@escaping AudioRender) -> (any ScreenAudioOutputPort)?

/// Pure POD C CoreAudio RT render callback: reads directly from `DishAudioRing*`
/// with zero Swift object unwrapping, zero ARC, zero locks, and zero exclusivity checks.
private let podScreenAudioRenderCallback: AURenderCallback = { refCon, _, _, _, frames, ioData in
    #if LOCK_STATS
    ThreadRole.screenAudio.enterThread()
    #endif
    guard let ioData else { return noErr }
    let ring = OpaquePointer(refCon)
    let channels = Int(dish_audio_ring_channels(ring))
    guard ioData.pointee.mNumberBuffers >= 1,
          let data = ioData.pointee.mBuffers.mData else
    {
        return noErr
    }
    let safeFrames = ScreenAudioOutputUnit.clampedFrameCount(
        requested: frames,
        dataByteSize: ioData.pointee.mBuffers.mDataByteSize,
        channels: channels
    )
    guard safeFrames > 0 else { return noErr }
    dish_audio_ring_read_resampled(ring, data.assumingMemoryBound(to: Float.self), UInt32(safeFrames))
    return noErr
}

/// System default output AudioUnit (`kAudioUnitSubType_DefaultOutput`) at 48 kHz
/// Float32 with 5 ms HAL buffer sizing (240 frames) and 2.0 / 5.1 / 7.1 layout.
final class ScreenAudioOutputUnit: ScreenAudioOutputPort, @unchecked Sendable {

    static let targetBufferFrames = UInt32(ScreenMediaConstants.audioFrameSamples)

    private let unit: AudioUnit
    private let render: AudioRender?
    private let retainedRing: ScreenAudioRing?
    private let ringRefCon: UnsafeMutableRawPointer?
    private let channels: Int
    private let started = AtomicBool(false)

    /// Production zero-Swift-exclusivity initializer pulling directly from POD C `ScreenAudioRing`.
    init?(ring: ScreenAudioRing) {
        guard let ringPtr = ring.rawRingPointer,
              let created = Self.makeDefaultOutputUnit() else { return nil }
        unit = created
        render = nil
        retainedRing = ring
        ringRefCon = ringPtr
        channels = ring.channels
        Self.configureLowLatencyHardwareBuffer()
        guard configureStreamFormat(created),
              configureChannelLayout(created),
              installPodRenderCallback(created, refCon: ringPtr) else
        {
            AudioComponentInstanceDispose(created)
            return nil
        }
    }

    /// Closure-backed initializer retained for tests and custom output factories.
    init?(channels: Int = ScreenMediaConstants.audioChannels, render: @escaping AudioRender) {
        guard let created = Self.makeDefaultOutputUnit() else { return nil }
        unit = created
        self.render = render
        retainedRing = nil
        ringRefCon = nil
        self.channels = (channels == 6 || channels == 8) ? channels : ScreenMediaConstants.audioChannels
        Self.configureLowLatencyHardwareBuffer()
        guard configureStreamFormat(created),
              configureChannelLayout(created),
              installClosureRenderCallback(created) else
        {
            AudioComponentInstanceDispose(created)
            return nil
        }
    }

    deinit {
        stop()
        AudioComponentInstanceDispose(unit)
    }

    func start() -> Bool {
        guard !started.getAndSet(true) else { return true }
        Self.configureLowLatencyHardwareBuffer()
        guard AudioUnitInitialize(unit) == noErr, AudioOutputUnitStart(unit) == noErr else {
            started.set(false)
            return false
        }
        return true
    }

    func stop() {
        guard started.getAndSet(false) else { return }
        AudioOutputUnitStop(unit)
        AudioUnitUninitialize(unit)
    }

    static func clampedFrameCount(requested: UInt32, dataByteSize: UInt32, channels: Int) -> Int {
        let bytesPerFrame = channels * MemoryLayout<Float>.size
        guard bytesPerFrame > 0 else { return 0 }
        let capacityFrames = Int(dataByteSize) / bytesPerFrame
        return min(Int(requested), capacityFrames)
    }

    /// Probes the default CoreAudio output device's channel count (snapped to 2, 6, or 8)
    /// so `Auto` audio format negotiates surround when an HDMI / multi-channel DAC is active.
    package static func probeMaxOutputChannels() -> Int {
        var deviceId = AudioDeviceID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        var defaultAddr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &defaultAddr, 0, nil, &size, &deviceId) == noErr,
              deviceId != AudioDeviceID(kAudioObjectUnknown) else
        {
            return ScreenMediaConstants.audioChannels
        }
        var streamAddr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyStreamConfiguration,
            mScope: kAudioObjectPropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
        var dataSize: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(deviceId, &streamAddr, 0, nil, &dataSize) == noErr,
              dataSize >= UInt32(MemoryLayout<AudioBufferList>.size) else
        {
            return ScreenMediaConstants.audioChannels
        }
        let raw = UnsafeMutableRawPointer.allocate(
            byteCount: Int(dataSize),
            alignment: MemoryLayout<AudioBufferList>.alignment
        )
        defer { raw.deallocate() }
        guard AudioObjectGetPropertyData(deviceId, &streamAddr, 0, nil, &dataSize, raw) == noErr else {
            return ScreenMediaConstants.audioChannels
        }
        let listPtr = raw.assumingMemoryBound(to: AudioBufferList.self)
        let buffers = UnsafeMutableAudioBufferListPointer(listPtr)
        let totalChannels = buffers.reduce(0) { $0 + Int($1.mNumberChannels) }
        if totalChannels >= 8 {
            return 8
        }
        if totalChannels >= 6 {
            return 6
        }
        return ScreenMediaConstants.audioChannels
    }

    /// Requests a 5 ms (240 frames @ 48 kHz) HAL IO buffer size on the default
    /// output device, clamped to the device's advertised safe frame-size range.
    @discardableResult
    static func configureLowLatencyHardwareBuffer(targetFrames: UInt32 = targetBufferFrames) -> UInt32? {
        var deviceId = AudioDeviceID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &deviceId) == noErr,
              deviceId != AudioDeviceID(kAudioObjectUnknown) else
        {
            return nil
        }
        var range = AudioValueRange(mMinimum: Double(targetFrames), mMaximum: Double(targetFrames))
        var rangeSize = UInt32(MemoryLayout<AudioValueRange>.size)
        var rangeAddr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyBufferFrameSizeRange,
            mScope: kAudioDevicePropertyScopeOutput,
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
            mScope: kAudioDevicePropertyScopeOutput,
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

    // MARK: - AudioUnit setup

    private static func makeDefaultOutputUnit() -> AudioUnit? {
        var desc = AudioComponentDescription(
            componentType: kAudioUnitType_Output,
            componentSubType: kAudioUnitSubType_DefaultOutput,
            componentManufacturer: kAudioUnitManufacturer_Apple,
            componentFlags: 0,
            componentFlagsMask: 0
        )
        guard let component = AudioComponentFindNext(nil, &desc) else { return nil }
        var created: AudioUnit?
        guard AudioComponentInstanceNew(component, &created) == noErr else { return nil }
        return created
    }

    private func configureStreamFormat(_ unit: AudioUnit) -> Bool {
        let bytesPerFrame = UInt32(channels * MemoryLayout<Float>.size)
        var format = AudioStreamBasicDescription(
            mSampleRate: Double(ScreenMediaConstants.audioSampleRate),
            mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked,
            mBytesPerPacket: bytesPerFrame,
            mFramesPerPacket: 1,
            mBytesPerFrame: bytesPerFrame,
            mChannelsPerFrame: UInt32(channels),
            mBitsPerChannel: 32,
            mReserved: 0
        )
        return AudioUnitSetProperty(
            unit,
            kAudioUnitProperty_StreamFormat,
            kAudioUnitScope_Input,
            0,
            &format,
            UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        ) == noErr
    }

    private func configureChannelLayout(_ unit: AudioUnit) -> Bool {
        guard channels > 2 else { return true }
        let tag: AudioChannelLayoutTag = channels == 8
            ? kAudioChannelLayoutTag_MPEG_7_1_C
            : kAudioChannelLayoutTag_MPEG_5_1_A
        var layout = AudioChannelLayout(
            mChannelLayoutTag: tag,
            mChannelBitmap: AudioChannelBitmap(rawValue: 0),
            mNumberChannelDescriptions: 0,
            mChannelDescriptions: AudioChannelDescription()
        )
        _ = AudioUnitSetProperty(
            unit,
            kAudioUnitProperty_AudioChannelLayout,
            kAudioUnitScope_Input,
            0,
            &layout,
            UInt32(MemoryLayout<AudioChannelLayout>.size)
        )
        return true
    }

    private func installPodRenderCallback(_ unit: AudioUnit, refCon: UnsafeMutableRawPointer) -> Bool {
        var callback = AURenderCallbackStruct(
            inputProc: podScreenAudioRenderCallback,
            inputProcRefCon: refCon
        )
        return AudioUnitSetProperty(
            unit,
            kAudioUnitProperty_SetRenderCallback,
            kAudioUnitScope_Input,
            0,
            &callback,
            UInt32(MemoryLayout<AURenderCallbackStruct>.size)
        ) == noErr
    }

    private func installClosureRenderCallback(_ unit: AudioUnit) -> Bool {
        var callback = AURenderCallbackStruct(
            inputProc: Self.closureRenderCallback,
            inputProcRefCon: Unmanaged.passUnretained(self).toOpaque()
        )
        return AudioUnitSetProperty(
            unit,
            kAudioUnitProperty_SetRenderCallback,
            kAudioUnitScope_Input,
            0,
            &callback,
            UInt32(MemoryLayout<AURenderCallbackStruct>.size)
        ) == noErr
    }

    fileprivate func fillFromClosure(_ list: UnsafeMutablePointer<AudioBufferList>, frames: UInt32) {
        ThreadRole.screenAudio.enterThread()
        guard let render,
              list.pointee.mNumberBuffers >= 1,
              let data = list.pointee.mBuffers.mData else
        {
            return
        }
        let safeFrames = Self.clampedFrameCount(
            requested: frames,
            dataByteSize: list.pointee.mBuffers.mDataByteSize,
            channels: channels
        )
        guard safeFrames > 0 else { return }
        render(data.assumingMemoryBound(to: Float.self), safeFrames)
    }

    private static let closureRenderCallback: AURenderCallback = { refCon, _, _, _, frames, ioData in
        guard let ioData else { return noErr }
        Unmanaged<ScreenAudioOutputUnit>.fromOpaque(refCon).takeUnretainedValue().fillFromClosure(ioData, frames: frames)
        return noErr
    }
}
