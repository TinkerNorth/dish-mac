// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.
//
// System Opus decoder through AudioToolbox for Protocol 6/7 & Moonlight PC sound:
// 48 kHz 5 ms packets (240 samples/channel, restricted low delay) supporting
// 2.0 stereo, 5.1 surround (6 ch), and 7.1 surround (8 ch) with in-place
// RFC 7845 Vorbis -> CoreAudio (MPEG_5_1_A / MPEG_7_1_C) channel remapping
// plus Protocol 7 `AUDIO_FLAG_PCM16` zero-latency S16LE fast path.

import AudioToolbox
import DishCore
import Foundation

private final class ScreenOpusInputState {
    static let drained: OSStatus = 0x6469_7368
    var data: UnsafeMutableRawPointer?
    var byteCount: UInt32 = 0
    var channels = UInt32(ScreenMediaConstants.audioChannels)
    var description = AudioStreamPacketDescription()
    var delivered = false

    func arm(data: UnsafeRawPointer?, byteCount: Int, channels: Int) {
        self.data = data.map(UnsafeMutableRawPointer.init(mutating:))
        self.byteCount = UInt32(byteCount)
        self.channels = UInt32(channels)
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
    ioData.pointee.mBuffers.mNumberChannels = state.channels
    ioData.pointee.mBuffers.mDataByteSize = state.byteCount
    ioData.pointee.mBuffers.mData = data
    ioPackets.pointee = 1
    if let outDesc {
        outDesc.pointee = withUnsafeMutablePointer(to: &state.description) { $0 }
    }
    return noErr
}

/// Zero-allocation 5 ms multichannel Opus (2.0 / 5.1 / 7.1) & PCM16 decoder.
final class ScreenOpusDecoder {

    static let framesPerPacket = ScreenMediaConstants.audioFrameSamples
    static let channels = ScreenMediaConstants.audioChannels
    static let samplesPerWindow = framesPerPacket * channels

    let channelCount: Int
    let windowSamples: Int

    private let converter: AudioConverterRef
    private let inputState = ScreenOpusInputState()
    private var outputBuffer: [Float]
    private let silenceBuffer: [Float]

    init?(channels: Int = ScreenMediaConstants.audioChannels) {
        let validChannels = (channels == 6 || channels == 8) ? channels : ScreenMediaConstants.audioChannels
        channelCount = validChannels
        windowSamples = Self.framesPerPacket * validChannels

        let bytesPerFrame = UInt32(validChannels * MemoryLayout<Float>.size)
        var pcm = AudioStreamBasicDescription(
            mSampleRate: Double(ScreenMediaConstants.audioSampleRate),
            mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked,
            mBytesPerPacket: bytesPerFrame,
            mFramesPerPacket: 1,
            mBytesPerFrame: bytesPerFrame,
            mChannelsPerFrame: UInt32(validChannels),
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
            mChannelsPerFrame: UInt32(validChannels),
            mBitsPerChannel: 0,
            mReserved: 0
        )
        var created: AudioConverterRef?
        guard AudioConverterNew(&opus, &pcm, &created) == noErr, let created else { return nil }
        if validChannels > 2 {
            Self.configureSurroundChannelLayout(created, channels: validChannels)
        }
        converter = created
        outputBuffer = [Float](repeating: 0, count: windowSamples)
        silenceBuffer = [Float](repeating: 0, count: windowSamples)
    }

    private static func configureSurroundChannelLayout(_ converter: AudioConverterRef, channels: Int) {
        let tag: AudioChannelLayoutTag = channels == 8
            ? kAudioChannelLayoutTag_MPEG_7_1_C
            : kAudioChannelLayoutTag_MPEG_5_1_A
        var layout = AudioChannelLayout(
            mChannelLayoutTag: tag,
            mChannelBitmap: AudioChannelBitmap(rawValue: 0),
            mNumberChannelDescriptions: 0,
            mChannelDescriptions: AudioChannelDescription()
        )
        _ = AudioConverterSetProperty(
            converter,
            kAudioConverterOutputChannelLayout,
            UInt32(MemoryLayout<AudioChannelLayout>.size),
            &layout
        )
    }

    deinit {
        AudioConverterDispose(converter)
    }

    /// Decode one 5 ms Opus packet (or uncompressed S16LE PCM16 when `isPcm16 == true`)
    /// into the preallocated scratch buffer and pass the slice to `consume`.
    func decode(_ packet: Data?, isPcm16: Bool = false, consume: (UnsafeBufferPointer<Float>) -> Void) {
        let producedSamples = isPcm16 ? decodePcm16IntoScratch(packet) : decodeIntoScratch(packet)
        guard producedSamples > 0 else {
            silenceBuffer.withUnsafeBufferPointer(consume)
            return
        }
        outputBuffer.withUnsafeBufferPointer { full in
            guard let base = full.baseAddress else { return }
            consume(UnsafeBufferPointer(start: base, count: producedSamples))
        }
    }

    /// Decode one 5 ms Opus packet and return the produced interleaved floats.
    func decode(_ packet: Data?, isPcm16: Bool = false) -> [Float] {
        let count = isPcm16 ? decodePcm16IntoScratch(packet) : decodeIntoScratch(packet)
        return count > 0 ? Array(outputBuffer.prefix(count)) : silenceBuffer
    }

    /// Emit one 5 ms silence concealment window without invoking the codec.
    func emitSilence(consume: (UnsafeBufferPointer<Float>) -> Void) {
        silenceBuffer.withUnsafeBufferPointer(consume)
    }

    /// In-place RFC 7845 Opus/Vorbis surround order -> CoreAudio MPEG order remap:
    /// - 5.1: `[FL, FC, FR, RL, RR, LFE]` -> `[FL, FR, FC, LFE, RL, RR]`
    /// - 7.1: `[FL, FC, FR, SL, SR, RL, RR, LFE]` -> `[FL, FR, FC, LFE, RL, RR, SL, SR]`
    static func remapVorbisSurroundInPlace(_ samples: inout [Float], frameCount: Int, channels: Int) {
        guard frameCount > 0 else { return }
        if channels == 6 {
            for frame in 0 ..< frameCount {
                let base = frame * 6
                let fc = samples[base + 1]
                let fr = samples[base + 2]
                let rl = samples[base + 3]
                let rr = samples[base + 4]
                let lfe = samples[base + 5]
                samples[base + 1] = fr
                samples[base + 2] = fc
                samples[base + 3] = lfe
                samples[base + 4] = rl
                samples[base + 5] = rr
            }
        } else if channels == 8 {
            for frame in 0 ..< frameCount {
                let base = frame * 8
                let fc = samples[base + 1]
                let fr = samples[base + 2]
                let sl = samples[base + 3]
                let sr = samples[base + 4]
                let rl = samples[base + 5]
                let rr = samples[base + 6]
                let lfe = samples[base + 7]
                samples[base + 1] = fr
                samples[base + 2] = fc
                samples[base + 3] = lfe
                samples[base + 4] = rl
                samples[base + 5] = rr
                samples[base + 6] = sl
                samples[base + 7] = sr
            }
        }
    }

    private func decodePcm16IntoScratch(_ packet: Data?) -> Int {
        guard let packet, packet.count >= 2 else { return 0 }
        let sampleCount = min(packet.count / 2, windowSamples)
        let aligned = (sampleCount / channelCount) * channelCount
        guard aligned > 0 else { return 0 }
        let scale: Float = 1.0 / 32768.0
        packet.withUnsafeBytes { raw in
            guard let base = raw.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return }
            for idx in 0 ..< aligned {
                let off = idx * 2
                let rawVal = UInt16(base[off]) | (UInt16(base[off + 1]) << 8)
                outputBuffer[idx] = Float(Int16(bitPattern: rawVal)) * scale
            }
        }
        return aligned
    }

    private func decodeIntoScratch(_ packet: Data?) -> Int {
        guard let packet, !packet.isEmpty else { return 0 }
        var producedFrames = UInt32(Self.framesPerPacket)
        let status: OSStatus = packet.withUnsafeBytes { raw in
            inputState.arm(data: raw.baseAddress, byteCount: raw.count, channels: channelCount)
            defer { inputState.disarm() }
            return outputBuffer.withUnsafeMutableBytes { outRaw in
                var list = AudioBufferList(
                    mNumberBuffers: 1,
                    mBuffers: AudioBuffer(
                        mNumberChannels: UInt32(channelCount),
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
        let frameCount = min(Int(producedFrames), Self.framesPerPacket)
        return frameCount * channelCount
    }
}
