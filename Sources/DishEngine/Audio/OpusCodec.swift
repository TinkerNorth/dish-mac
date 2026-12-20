// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.
//
// The system's Opus codec through AudioToolbox, in the wire's fixed shape:
// 48 kHz, one 20 ms frame per packet, interleaved float samples on the PCM
// side. No third-party code: macOS ships the codec. AudioToolbox exposes the
// bitrate but not the encoder's FEC or DTX, and no packet-loss concealment
// on the decoder, so a concealed window plays as silence here.

import AudioToolbox
import DishCore
import Foundation

/// The PCM shape both halves speak: 48 kHz float32, interleaved.
private func pcmDescription(channels: Int) -> AudioStreamBasicDescription {
    let bytesPerFrame = UInt32(channels * MemoryLayout<Float>.size)
    return AudioStreamBasicDescription(
        mSampleRate: Double(AudioWire.sampleRate),
        mFormatID: kAudioFormatLinearPCM,
        mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked,
        mBytesPerPacket: bytesPerFrame,
        mFramesPerPacket: 1,
        mBytesPerFrame: bytesPerFrame,
        mChannelsPerFrame: UInt32(channels),
        mBitsPerChannel: 32,
        mReserved: 0
    )
}

private func opusDescription(channels: Int) -> AudioStreamBasicDescription {
    AudioStreamBasicDescription(
        mSampleRate: Double(AudioWire.sampleRate),
        mFormatID: kAudioFormatOpus,
        mFormatFlags: 0,
        mBytesPerPacket: 0,
        mFramesPerPacket: UInt32(AudioWire.samplesPerChannel),
        mBytesPerFrame: 0,
        mChannelsPerFrame: UInt32(channels),
        mBitsPerChannel: 0,
        mReserved: 0
    )
}

/// Reusable one-shot input descriptor handed to AudioToolbox's converter callback:
/// avoids per-frame class allocation and input byte copying. Pointer lifetime is
/// strictly scoped to each `AudioConverterFillComplexBuffer` invocation.
private final class OneShotInput {
    static let drained: OSStatus = 0x6469_7368 // "dish": not a system code
    var data: UnsafeMutableRawPointer?
    var byteCount: UInt32 = 0
    var packets: UInt32 = 0
    let channels: UInt32
    var description = AudioStreamPacketDescription()
    var delivered = false

    init(channels: UInt32) {
        self.channels = channels
    }

    func arm(data: UnsafeRawPointer?, byteCount: Int, packets: UInt32) {
        self.data = data.map(UnsafeMutableRawPointer.init(mutating:))
        self.byteCount = UInt32(byteCount)
        self.packets = packets
        description = AudioStreamPacketDescription(mStartOffset: 0, mVariableFramesInPacket: 0, mDataByteSize: UInt32(byteCount))
        delivered = false
    }

    func disarm() {
        data = nil
        byteCount = 0
        delivered = true
    }
}

private let provideOnce: AudioConverterComplexInputDataProc = { _, ioPackets, ioData, outDescriptions, userData in
    guard let userData else { return OneShotInput.drained }
    let input = Unmanaged<OneShotInput>.fromOpaque(userData).takeUnretainedValue()
    guard !input.delivered, let data = input.data else {
        ioPackets.pointee = 0
        return OneShotInput.drained
    }
    input.delivered = true
    ioData.pointee.mNumberBuffers = 1
    ioData.pointee.mBuffers.mNumberChannels = input.channels
    ioData.pointee.mBuffers.mDataByteSize = input.byteCount
    ioData.pointee.mBuffers.mData = data
    ioPackets.pointee = input.packets
    if let outDescriptions {
        outDescriptions.pointee = withUnsafeMutablePointer(to: &input.description) { $0 }
    }
    return noErr
}

/// One 20 ms frame of interleaved samples in, one Opus packet out.
/// Reuses preallocated scratch buffers so steady-state encoding does zero
/// intermediate heap allocations.
final class OpusEncoder {
    private static let outputScratchBytes = 4000

    private let converter: AudioConverterRef
    private let channels: Int
    private let inputState: OneShotInput
    private var outputBuffer = [UInt8](repeating: 0, count: OpusEncoder.outputScratchBytes)

    /// Nil when the system has no Opus encoder for this shape.
    init?(channels: Int, bitrate: Int) {
        var pcm = pcmDescription(channels: channels)
        var opus = opusDescription(channels: channels)
        var converter: AudioConverterRef?
        guard AudioConverterNew(&pcm, &opus, &converter) == noErr, let converter else { return nil }
        var rate = UInt32(bitrate)
        AudioConverterSetProperty(converter, kAudioConverterEncodeBitRate, UInt32(MemoryLayout<UInt32>.size), &rate)
        self.converter = converter
        self.channels = channels
        inputState = OneShotInput(channels: UInt32(channels))
    }

    deinit {
        AudioConverterDispose(converter)
    }

    /// Exactly 960 samples per channel; anything else is nil, as is a frame
    /// the codec declined.
    func encode(_ samples: [Float]) -> Data? {
        guard samples.count == AudioWire.samplesPerChannel * channels else { return nil }
        var description = AudioStreamPacketDescription()
        var packets: UInt32 = 1
        let status: OSStatus = samples.withUnsafeBytes { inputRaw in
            inputState.arm(data: inputRaw.baseAddress, byteCount: inputRaw.count, packets: UInt32(AudioWire.samplesPerChannel))
            defer { inputState.disarm() }
            return outputBuffer.withUnsafeMutableBytes { raw in
                var list = AudioBufferList(
                    mNumberBuffers: 1,
                    mBuffers: AudioBuffer(mNumberChannels: UInt32(channels), mDataByteSize: UInt32(raw.count), mData: raw.baseAddress)
                )
                return AudioConverterFillComplexBuffer(
                    converter,
                    provideOnce,
                    Unmanaged.passUnretained(inputState).toOpaque(),
                    &packets,
                    &list,
                    &description
                )
            }
        }
        guard status == noErr || status == OneShotInput.drained, packets == 1, description.mDataByteSize > 0 else { return nil }
        let start = Int(description.mStartOffset)
        let count = Int(description.mDataByteSize)
        return outputBuffer.withUnsafeBytes { raw in
            guard let base = raw.baseAddress, start >= 0, count > 0, start + count <= raw.count else { return nil }
            return Data(bytes: base.advanced(by: start), count: count)
        }
    }
}

/// One Opus packet in, 960 interleaved samples per channel out.
/// Reuses preallocated PCM and silence scratch buffers so steady-state decoding
/// performs zero per-frame 8 KB heap allocations.
final class OpusDecoder {
    private let converter: AudioConverterRef
    private let channels: Int
    private let sampleCount: Int
    private let inputState: OneShotInput
    private var outputBuffer: [Float]
    private let silenceBuffer: [Float]

    init?(channels: Int) {
        var pcm = pcmDescription(channels: channels)
        var opus = opusDescription(channels: channels)
        var converter: AudioConverterRef?
        guard AudioConverterNew(&opus, &pcm, &converter) == noErr, let converter else { return nil }
        self.converter = converter
        self.channels = channels
        sampleCount = AudioWire.samplesPerChannel * channels
        inputState = OneShotInput(channels: UInt32(channels))
        outputBuffer = [Float](repeating: 0, count: sampleCount)
        silenceBuffer = [Float](repeating: 0, count: sampleCount)
    }

    deinit {
        AudioConverterDispose(converter)
    }

    /// Zero-allocation decode into the decoder's preallocated scratch buffer,
    /// handing the resulting PCM slice straight to `consume` (e.g. `WindowRing.write`).
    func decode(_ packet: Data?, consume: (UnsafeBufferPointer<Float>) -> Void) {
        guard decodeIntoScratch(packet) else {
            silenceBuffer.withUnsafeBufferPointer(consume)
            return
        }
        outputBuffer.withUnsafeBufferPointer(consume)
    }

    /// A packet decodes to one window; nil, a concealed window, is silence
    /// of the same length, as is a packet the codec rejected.
    func decode(_ packet: Data?) -> [Float] {
        decodeIntoScratch(packet) ? outputBuffer : silenceBuffer
    }

    private func decodeIntoScratch(_ packet: Data?) -> Bool {
        guard let packet, !packet.isEmpty else { return false }
        let frames = AudioWire.samplesPerChannel
        var produced = UInt32(frames)
        let status: OSStatus = packet.withUnsafeBytes { packetRaw in
            inputState.arm(data: packetRaw.baseAddress, byteCount: packetRaw.count, packets: 1)
            defer { inputState.disarm() }
            return outputBuffer.withUnsafeMutableBytes { raw in
                var list = AudioBufferList(
                    mNumberBuffers: 1,
                    mBuffers: AudioBuffer(mNumberChannels: UInt32(channels), mDataByteSize: UInt32(raw.count), mData: raw.baseAddress)
                )
                return AudioConverterFillComplexBuffer(
                    converter,
                    provideOnce,
                    Unmanaged.passUnretained(inputState).toOpaque(),
                    &produced,
                    &list,
                    nil
                )
            }
        }
        guard status == noErr || status == OneShotInput.drained, produced > 0 else { return false }
        let written = min(Int(produced) * channels, sampleCount)
        if written < sampleCount {
            for index in written ..< sampleCount {
                outputBuffer[index] = 0
            }
        }
        return true
    }
}
