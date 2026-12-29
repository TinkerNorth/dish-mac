// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.
//
// System Opus decoder through AudioToolbox for Protocol 6/7 & Moonlight PC sound:
// 48 kHz 5 ms packets (240 samples/channel, restricted low delay) supporting
// 2.0 stereo, 5.1 surround (6 ch), and 7.1 surround (8 ch) via canonical
// RFC 7845 `OpusHead` magic cookies + CoreAudio `MPEG_5_1_A` / `MPEG_7_1_C`
// output channel layouts, plus Protocol 7 `AUDIO_FLAG_PCM16` fast path.

import AudioToolbox
import DishCore
import Foundation

final class ScreenOpusInputState {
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

let screenOpusInputProc: AudioConverterComplexInputDataProc = { _, ioPackets, ioData, outDesc, userData in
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
    let usesMultistreamBank: Bool
    private(set) var magicCookieStatus: OSStatus = noErr
    private(set) var outputLayoutStatus: OSStatus = noErr
    private(set) var lastDecodeStatus: OSStatus = noErr

    private let converter: AudioConverterRef?
    private let multistreamBank: ScreenOpusMultistreamBank?
    private let inputState = ScreenOpusInputState()
    private var outputBuffer: [Float]
    private let silenceBuffer: [Float]

    init?(channels: Int = ScreenMediaConstants.audioChannels, forceMultistreamBank: Bool = false) {
        let validChannels = (channels == 6 || channels == 8) ? channels : ScreenMediaConstants.audioChannels
        channelCount = validChannels
        windowSamples = Self.framesPerPacket * validChannels

        if validChannels > 2, forceMultistreamBank {
            guard let bank = ScreenOpusMultistreamBank(channels: validChannels) else { return nil }
            converter = nil
            multistreamBank = bank
            usesMultistreamBank = true
        } else if let native = Self.makeNativeConverter(channels: validChannels) {
            converter = native.converter
            multistreamBank = nil
            usesMultistreamBank = false
            magicCookieStatus = native.cookieStatus
            outputLayoutStatus = native.layoutStatus
        } else if validChannels > 2, let bank = ScreenOpusMultistreamBank(channels: validChannels) {
            converter = nil
            multistreamBank = bank
            usesMultistreamBank = true
        } else {
            return nil
        }
        outputBuffer = [Float](repeating: 0, count: windowSamples)
        silenceBuffer = [Float](repeating: 0, count: windowSamples)
    }

    static func makeAudioConverter(channels: Int) -> AudioConverterRef? {
        let bytesPerFrame = UInt32(channels * MemoryLayout<Float>.size)
        var pcm = AudioStreamBasicDescription(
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
        var opus = AudioStreamBasicDescription(
            mSampleRate: Double(ScreenMediaConstants.audioSampleRate),
            mFormatID: kAudioFormatOpus,
            mFormatFlags: 0,
            mBytesPerPacket: 0,
            mFramesPerPacket: UInt32(Self.framesPerPacket),
            mBytesPerFrame: 0,
            mChannelsPerFrame: UInt32(channels),
            mBitsPerChannel: 0,
            mReserved: 0
        )
        var created: AudioConverterRef?
        guard AudioConverterNew(&opus, &pcm, &created) == noErr, let created else { return nil }
        return created
    }

    private static func makeNativeConverter(
        channels: Int
    ) -> (converter: AudioConverterRef, cookieStatus: OSStatus, layoutStatus: OSStatus)? {
        guard let created = makeAudioConverter(channels: channels) else { return nil }
        guard channels > 2 else { return (created, noErr, noErr) }
        let statuses = configureSurroundChannelLayout(created, channels: channels)
        guard statuses.cookie == noErr, statuses.layout == noErr else {
            AudioConverterDispose(created)
            return nil
        }
        return (created, statuses.cookie, statuses.layout)
    }

    private static func configureSurroundChannelLayout(
        _ converter: AudioConverterRef,
        channels: Int
    ) -> (cookie: OSStatus, layout: OSStatus) {
        let cookie = opusHeadMagicCookie(channels: channels)
        let cookieStatus: OSStatus = cookie.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return OSStatus(paramErr) }
            return AudioConverterSetProperty(
                converter,
                kAudioConverterDecompressionMagicCookie,
                UInt32(raw.count),
                base
            )
        }
        let tag: AudioChannelLayoutTag = channels == 8
            ? kAudioChannelLayoutTag_MPEG_7_1_C
            : kAudioChannelLayoutTag_MPEG_5_1_A
        var layout = AudioChannelLayout(
            mChannelLayoutTag: tag,
            mChannelBitmap: AudioChannelBitmap(rawValue: 0),
            mNumberChannelDescriptions: 0,
            mChannelDescriptions: AudioChannelDescription()
        )
        let layoutStatus = AudioConverterSetProperty(
            converter,
            kAudioConverterOutputChannelLayout,
            UInt32(MemoryLayout<AudioChannelLayout>.size),
            &layout
        )
        return (cookieStatus, layoutStatus)
    }

    /// Canonical RFC 7845 `OpusHead` decompression magic cookie for 5.1 (6 ch)
    /// and 7.1 (8 ch) Opus multistream packets (mapping family 1, Vorbis order).
    static func opusHeadMagicCookie(channels: Int) -> [UInt8] {
        // 8B "OpusHead" + 1B version(1) + 1B ch + 2B preSkip(0) + 4B 48000Hz LE + 2B gain(0)
        var head: [UInt8] = [
            0x4F, 0x70, 0x75, 0x73, 0x48, 0x65, 0x61, 0x64,
            1, UInt8(clamping: channels),
            0, 0,
            0x80, 0xBB, 0x00, 0x00,
            0, 0
        ]
        if channels == 8 {
            // Family 1 (Vorbis 7.1): 5 streams, 3 coupled, [0, 6, 1, 2, 3, 4, 5, 7]
            head.append(contentsOf: [1, 5, 3, 0, 6, 1, 2, 3, 4, 5, 7])
        } else if channels == 6 {
            // Family 1 (Vorbis 5.1): 4 streams, 2 coupled, [0, 4, 1, 2, 3, 5]
            head.append(contentsOf: [1, 4, 2, 0, 4, 1, 2, 3, 5])
        } else {
            // Family 0 (Mono/Stereo)
            head.append(0)
        }
        return head
    }

    deinit {
        if let converter {
            AudioConverterDispose(converter)
        }
    }

    /// Decode one 5 ms Opus packet directly from a raw pointer (zero `Data` copy)
    /// into the preallocated scratch buffer and pass the slice to `consume`.
    func decodeRaw(
        bytes: UnsafeRawPointer?,
        count: Int,
        isPcm16: Bool = false,
        consume: (UnsafeBufferPointer<Float>) -> Void
    ) {
        let producedSamples = isPcm16
            ? decodePcm16RawIntoScratch(bytes: bytes, count: count)
            : decodeRawIntoScratch(bytes: bytes, count: count)
        guard producedSamples > 0 else {
            silenceBuffer.withUnsafeBufferPointer(consume)
            return
        }
        outputBuffer.withUnsafeBufferPointer { full in
            guard let base = full.baseAddress else { return }
            consume(UnsafeBufferPointer(start: base, count: producedSamples))
        }
    }

    /// Decode one 5 ms Opus packet (or uncompressed S16LE PCM16 when `isPcm16 == true`)
    /// into the preallocated scratch buffer and pass the slice to `consume`.
    func decode(_ packet: Data?, isPcm16: Bool = false, consume: (UnsafeBufferPointer<Float>) -> Void) {
        guard let packet else {
            silenceBuffer.withUnsafeBufferPointer(consume)
            return
        }
        packet.withUnsafeBytes { raw in
            decodeRaw(bytes: raw.baseAddress, count: raw.count, isPcm16: isPcm16, consume: consume)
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

    private func decodePcm16IntoScratch(_ packet: Data?) -> Int {
        guard let packet else { return 0 }
        return packet.withUnsafeBytes { raw in
            decodePcm16RawIntoScratch(bytes: raw.baseAddress, count: raw.count)
        }
    }

    private func decodePcm16RawIntoScratch(bytes: UnsafeRawPointer?, count: Int) -> Int {
        guard let bytes, count >= 2 else { return 0 }
        let sampleCount = min(count / 2, windowSamples)
        let aligned = (sampleCount / channelCount) * channelCount
        guard aligned > 0 else { return 0 }
        let scale: Float = 1.0 / 32768.0
        let base = bytes.assumingMemoryBound(to: UInt8.self)
        for idx in 0 ..< aligned {
            let off = idx * 2
            let rawVal = UInt16(base[off]) | (UInt16(base[off + 1]) << 8)
            outputBuffer[idx] = Float(Int16(bitPattern: rawVal)) * scale
        }
        if channelCount > 2 {
            // ERR-WIRE-02: AUDIO_FLAG_PCM16 wire order is unconditionally RFC 7845 Vorbis.
            let frames = aligned / channelCount
            outputBuffer.withUnsafeMutableBufferPointer { dst in
                if let ptr = dst.baseAddress {
                    AudioChannelLayoutMath.remapVorbisToCoreAudioInPlace(ptr, frameCount: frames, channels: channelCount)
                }
            }
        }
        return aligned
    }

    private func decodeIntoScratch(_ packet: Data?) -> Int {
        guard let packet else { return 0 }
        return packet.withUnsafeBytes { raw in
            decodeRawIntoScratch(bytes: raw.baseAddress, count: raw.count)
        }
    }

    private func decodeRawIntoScratch(bytes: UnsafeRawPointer?, count: Int) -> Int {
        guard let bytes, count > 0 else { return 0 }
        if let multistreamBank {
            let result = multistreamBank.decode(UnsafeRawBufferPointer(start: bytes, count: count), into: &outputBuffer)
            lastDecodeStatus = result.status
            guard result.status == noErr, result.frames > 0 else { return 0 }
            return result.frames * channelCount
        }
        guard let converter else { return 0 }
        var producedFrames = UInt32(Self.framesPerPacket)
        inputState.arm(data: bytes, byteCount: count, channels: channelCount)
        defer { inputState.disarm() }
        let status: OSStatus = outputBuffer.withUnsafeMutableBytes { outRaw in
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
        lastDecodeStatus = (status == ScreenOpusInputState.drained) ? noErr : status
        guard status == noErr || status == ScreenOpusInputState.drained, producedFrames > 0 else { return 0 }
        let frameCount = min(Int(producedFrames), Self.framesPerPacket)
        return frameCount * channelCount
    }
}

/// Pre-allocated 3-bank (`2.0`, `5.1`, `7.1`) Opus/PCM16 decoder pool owned by
/// `ThreadRole.screenAudio` (`decodeQueue`) so live mid-stream channel switches
/// take O(1) time with ZERO `AudioConverterNew` and ZERO heap allocations (`ERR-WIRE-16`).
final class ScreenOpusDecoderBank {
    private let stereo: ScreenOpusDecoder?
    private let surround51: ScreenOpusDecoder?
    private let surround71: ScreenOpusDecoder?

    init() {
        stereo = ScreenOpusDecoder(channels: ScreenMediaConstants.audioChannels)
        surround51 = ScreenOpusDecoder(channels: ScreenMediaConstants.audioChannels51)
        surround71 = ScreenOpusDecoder(channels: ScreenMediaConstants.audioChannels71)
    }

    func decoder(for channels: Int) -> ScreenOpusDecoder? {
        switch channels {
        case ScreenMediaConstants.audioChannels71: surround71 ?? stereo
        case ScreenMediaConstants.audioChannels51: surround51 ?? stereo
        default: stereo
        }
    }
}
