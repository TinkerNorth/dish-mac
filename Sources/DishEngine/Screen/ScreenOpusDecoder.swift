// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.
//
// System Opus decoder through AudioToolbox for protocol-6 PC sound:
// 48 kHz stereo, 5 ms packets (240 samples/channel, restricted low delay),
// interleaved float32 PCM output.
//
// Empirical finding (verified by `ScreenOpusProbeTests`):
// `AudioConverterNew` natively accepts `kAudioFormatOpus` with
// `mFramesPerPacket = 240` (48 kHz stereo). The first packet emits 120 frames
// (after CELT's 2.5 ms overlap/priming lookahead) and every subsequent packet
// emits the exact 240 frames (480 stereo floats).

import AudioToolbox
import DishCore
import Foundation

private final class ScreenOpusInputState {
    static let drained: OSStatus = 0x6469_7368
    var data: UnsafeMutableRawPointer?
    var byteCount: UInt32 = 0
    var description = AudioStreamPacketDescription()
    var delivered = false

    func arm(data: UnsafeRawPointer?, byteCount: Int) {
        self.data = data.map(UnsafeMutableRawPointer.init(mutating:))
        self.byteCount = UInt32(byteCount)
        description = AudioStreamPacketDescription(
            mStartOffset: 0,
            mVariableFramesInPacket: 0,
            mDataByteSize: UInt32(byteCount)
        )
        delivered = false
    }

    func disarm() {
        data = nil
        byteCount = 0
        delivered = true
    }
}

private let screenOpusInputProc: AudioConverterComplexInputDataProc = { _, ioPackets, ioData, outDesc, userData in
    guard let userData else { return ScreenOpusInputState.drained }
    let state = Unmanaged<ScreenOpusInputState>.fromOpaque(userData).takeUnretainedValue()
    guard !state.delivered, let data = state.data else {
        ioPackets.pointee = 0
        return ScreenOpusInputState.drained
    }
    state.delivered = true
    ioData.pointee.mNumberBuffers = 1
    ioData.pointee.mBuffers.mNumberChannels = UInt32(ScreenMediaConstants.audioChannels)
    ioData.pointee.mBuffers.mDataByteSize = state.byteCount
    ioData.pointee.mBuffers.mData = data
    ioPackets.pointee = 1
    if let outDesc {
        outDesc.pointee = withUnsafeMutablePointer(to: &state.description) { $0 }
    }
    return noErr
}

/// Zero-allocation 5 ms stereo Opus decoder wrapping `AudioToolbox`.
final class ScreenOpusDecoder {

    static let framesPerPacket = ScreenMediaConstants.audioFrameSamples
    static let channels = ScreenMediaConstants.audioChannels
    static let samplesPerWindow = framesPerPacket * channels

    private let converter: AudioConverterRef
    private let inputState = ScreenOpusInputState()
    private var outputBuffer: [Float]
    private let silenceBuffer: [Float]

    init?() {
        let bytesPerFrame = UInt32(Self.channels * MemoryLayout<Float>.size)
        var pcm = AudioStreamBasicDescription(
            mSampleRate: Double(ScreenMediaConstants.audioSampleRate),
            mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked,
            mBytesPerPacket: bytesPerFrame,
            mFramesPerPacket: 1,
            mBytesPerFrame: bytesPerFrame,
            mChannelsPerFrame: UInt32(Self.channels),
            mBitsPerChannel: 32,
            mReserved: 0
        )
        var opus = AudioStreamBasicDescription(
            mSampleRate: Double(ScreenMediaConstants.audioSampleRate),
            mFormatID: kAudioFormatOpus,
            mFormatFlags: 0,
            mBytesPerPacket: 0,
            mFramesPerPacket: UInt32(Self.framesPerPacket),
            mBytesPerFrame: 0,
            mChannelsPerFrame: UInt32(Self.channels),
            mBitsPerChannel: 0,
            mReserved: 0
        )
        var created: AudioConverterRef?
        guard AudioConverterNew(&opus, &pcm, &created) == noErr, let created else { return nil }
        converter = created
        outputBuffer = [Float](repeating: 0, count: Self.samplesPerWindow)
        silenceBuffer = [Float](repeating: 0, count: Self.samplesPerWindow)
    }

    deinit {
        AudioConverterDispose(converter)
    }

    /// Decode one 5 ms Opus packet into the reusable scratch buffer and pass
    /// the exact produced interleaved float slice to `consume`. Emits one full
    /// 5 ms silence window when `packet` is nil, empty, or rejected.
    func decode(_ packet: Data?, consume: (UnsafeBufferPointer<Float>) -> Void) {
        let producedSamples = decodeIntoScratch(packet)
        guard producedSamples > 0 else {
            silenceBuffer.withUnsafeBufferPointer(consume)
            return
        }
        outputBuffer.withUnsafeBufferPointer { full in
            guard let base = full.baseAddress else { return }
            consume(UnsafeBufferPointer(start: base, count: producedSamples))
        }
    }

    /// Decode one 5 ms Opus packet and return the produced stereo floats.
    func decode(_ packet: Data?) -> [Float] {
        let count = decodeIntoScratch(packet)
        return count > 0 ? Array(outputBuffer.prefix(count)) : silenceBuffer
    }

    /// Emit one 5 ms silence concealment window without invoking the codec.
    func emitSilence(consume: (UnsafeBufferPointer<Float>) -> Void) {
        silenceBuffer.withUnsafeBufferPointer(consume)
    }

    private func decodeIntoScratch(_ packet: Data?) -> Int {
        guard let packet, !packet.isEmpty else { return 0 }
        var producedFrames = UInt32(Self.framesPerPacket)
        let status: OSStatus = packet.withUnsafeBytes { raw in
            inputState.arm(data: raw.baseAddress, byteCount: raw.count)
            defer { inputState.disarm() }
            return outputBuffer.withUnsafeMutableBytes { outRaw in
                var list = AudioBufferList(
                    mNumberBuffers: 1,
                    mBuffers: AudioBuffer(
                        mNumberChannels: UInt32(Self.channels),
                        mDataByteSize: UInt32(outRaw.count),
                        mData: outRaw.baseAddress
                    )
                )
                return AudioConverterFillComplexBuffer(
                    converter,
                    screenOpusInputProc,
                    Unmanaged.passUnretained(inputState).toOpaque(),
                    &producedFrames,
                    &list,
                    nil
                )
            }
        }
        guard status == noErr || status == ScreenOpusInputState.drained, producedFrames > 0 else { return 0 }
        return min(Int(producedFrames) * Self.channels, Self.samplesPerWindow)
    }
}
