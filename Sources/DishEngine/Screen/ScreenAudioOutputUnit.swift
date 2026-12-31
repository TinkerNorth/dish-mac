// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.
//
// macOS `kAudioUnitSubType_DefaultOutput` AudioUnit at 48 kHz Float32 PCM
// (2.0 stereo, 5.1, or 7.1 surround): explicitly configures HAL
// `kAudioDevicePropertyBufferFrameSize = 240` (5 ms), saves/restores the
// original HAL buffer on stop (`APP-EDGE-16`), and pulls directly from POD C
// `DishAudioRing` with ZERO Swift ARC, ZERO closures, and ZERO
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

/// Opens the port that plays a ring; nil when the device refuses it.
typealias ScreenAudioOutputFactory = (ScreenAudioRing) -> (any ScreenAudioOutputPort)?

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
    private let retainedRing: ScreenAudioRing
    private let channels: Int
    private let started = AtomicBool(false)
    var savedBufferDeviceId = AudioDeviceID(kAudioObjectUnknown)
    var savedOriginalBufferFrames: UInt32?
    var appliedBufferFrames: UInt32?

    /// Pulls directly from the POD C `ScreenAudioRing`, with no Swift exclusivity check.
    init?(ring: ScreenAudioRing) {
        guard let ringPtr = ring.rawRingPointer,
              let created = Self.makeDefaultOutputUnit() else { return nil }
        unit = created
        retainedRing = ring
        channels = ring.channels
        guard configureStreamFormat(created),
              configureChannelLayout(created),
              installPodRenderCallback(created, refCon: ringPtr) else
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
        captureAndApplyLowLatencyBuffer()
        guard AudioUnitInitialize(unit) == noErr, AudioOutputUnitStart(unit) == noErr else {
            restoreHardwareBufferIfNeeded()
            started.set(false)
            return false
        }
        return true
    }

    func stop() {
        guard started.getAndSet(false) else { return }
        AudioOutputUnitStop(unit)
        AudioUnitUninitialize(unit)
        restoreHardwareBufferIfNeeded()
    }

    static func clampedFrameCount(requested: UInt32, dataByteSize: UInt32, channels: Int) -> Int {
        let bytesPerFrame = channels * MemoryLayout<Float>.size
        guard bytesPerFrame > 0 else { return 0 }
        let capacityFrames = Int(dataByteSize) / bytesPerFrame
        return min(Int(requested), capacityFrames)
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
}
