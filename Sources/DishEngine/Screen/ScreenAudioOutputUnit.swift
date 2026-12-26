// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.
//
// macOS `kAudioUnitSubType_DefaultOutput` AudioUnit pulling interleaved 48 kHz
// stereo float32 PCM from `ScreenAudioRing` with zero locks on `ThreadRole.screenAudio`.

import AudioToolbox
import DishCore
import Foundation

/// Seam for `ScreenAudioPlayer` so tests can pump render callbacks without audio hardware.
protocol ScreenAudioOutputPort: AnyObject {
    func start() -> Bool
    func stop()
}

typealias ScreenAudioOutputFactory = (@escaping AudioRender) -> (any ScreenAudioOutputPort)?

/// System default output AudioUnit (`kAudioUnitSubType_DefaultOutput`) at 48 kHz stereo float32.
final class ScreenAudioOutputUnit: ScreenAudioOutputPort, @unchecked Sendable {

    private let unit: AudioUnit
    private let render: AudioRender
    private let channels = ScreenMediaConstants.audioChannels
    private let started = AtomicBool(false)

    init?(render: @escaping AudioRender) {
        guard let created = Self.makeDefaultOutputUnit() else { return nil }
        unit = created
        self.render = render
        guard configureStreamFormat(created), installRenderCallback(created) else {
            AudioComponentInstanceDispose(created)
            return nil
        }
    }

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

    private func installRenderCallback(_ unit: AudioUnit) -> Bool {
        var callback = AURenderCallbackStruct(
            inputProc: Self.renderCallback,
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

    deinit {
        stop()
        AudioComponentInstanceDispose(unit)
    }

    func start() -> Bool {
        guard !started.getAndSet(true) else { return true }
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

    fileprivate func fill(_ list: UnsafeMutablePointer<AudioBufferList>, frames: UInt32) {
        ThreadRole.screenAudio.enterThread()
        guard list.pointee.mNumberBuffers >= 1,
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

    static func clampedFrameCount(requested: UInt32, dataByteSize: UInt32, channels: Int) -> Int {
        let bytesPerFrame = channels * MemoryLayout<Float>.size
        guard bytesPerFrame > 0 else { return 0 }
        let capacityFrames = Int(dataByteSize) / bytesPerFrame
        return min(Int(requested), capacityFrames)
    }

    private static let renderCallback: AURenderCallback = { refCon, _, _, _, frames, ioData in
        guard let ioData else { return noErr }
        Unmanaged<ScreenAudioOutputUnit>.fromOpaque(refCon).takeUnretainedValue().fill(ioData, frames: frames)
        return noErr
    }
}
