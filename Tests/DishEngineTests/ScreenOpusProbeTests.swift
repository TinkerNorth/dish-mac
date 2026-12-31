// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.
//
// Empirical 5 ms Opus probe + unit tests for `ScreenOpusDecoder`,
// `ScreenAudioRing`, and `ScreenAudioPlayer` (REDUNDANT recovery, silence
// gaps, and headphone unplug route callback).

import AudioToolbox
import DishCore
import Foundation
import XCTest
@testable import DishEngine

private final class FakeScreenAudioPort: ScreenAudioOutputPort {
    private let render: AudioRender
    var started = false
    var stopped = false

    init(render: @escaping AudioRender) {
        self.render = render
    }

    func start() -> Bool {
        started = true
        return true
    }

    func stop() {
        stopped = true
    }

    func pull(frames: Int) -> [Float] {
        var out = [Float](repeating: 0, count: frames * ScreenMediaConstants.audioChannels)
        out.withUnsafeMutableBufferPointer { buf in
            guard let base = buf.baseAddress else { return }
            render(base, frames)
        }
        return out
    }
}

private final class FakeOutputRouteMonitor: ScreenOutputRouteMonitoring, @unchecked Sendable {
    private var handler: (@Sendable () -> Void)?
    private(set) var started = false
    private(set) var stopped = false

    func start(onOutputLost: @escaping @Sendable () -> Void) {
        started = true
        handler = onOutputLost
    }

    func stop() {
        stopped = true
        handler = nil
    }

    func simulateUnplug() {
        handler?()
    }
}

/// Helper encoding genuine 5 ms (240 frames @ 48 kHz stereo, TOC `0xEC`) Opus packets
/// via macOS `AudioToolbox` for round-trip tests.
final class FiveMsOpusTestEncoder {
    private final class InputBox {
        static let drained: OSStatus = 0x6469_7368
        var ptr: UnsafeMutableRawPointer?
        var byteCount: UInt32 = 0
        var delivered = false
    }

    private static let provide: AudioConverterComplexInputDataProc = { _, ioPackets, ioData, _, userData in
        guard let userData else { return InputBox.drained }
        let box = Unmanaged<InputBox>.fromOpaque(userData).takeUnretainedValue()
        guard !box.delivered, let ptr = box.ptr else {
            ioPackets.pointee = 0
            return InputBox.drained
        }
        box.delivered = true
        ioData.pointee.mNumberBuffers = 1
        ioData.pointee.mBuffers.mNumberChannels = 2
        ioData.pointee.mBuffers.mDataByteSize = box.byteCount
        ioData.pointee.mBuffers.mData = ptr
        ioPackets.pointee = 240
        return noErr
    }

    private let converter: AudioConverterRef
    private let inputBox = InputBox()
    private var scratch = [UInt8](repeating: 0, count: 4000)
    private var sampleCursor = 0

    init?() {
        var pcm = AudioStreamBasicDescription(
            mSampleRate: 48000,
            mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked,
            mBytesPerPacket: 8,
            mFramesPerPacket: 1,
            mBytesPerFrame: 8,
            mChannelsPerFrame: 2,
            mBitsPerChannel: 32,
            mReserved: 0
        )
        var opus = AudioStreamBasicDescription(
            mSampleRate: 48000,
            mFormatID: kAudioFormatOpus,
            mFormatFlags: 0,
            mBytesPerPacket: 0,
            mFramesPerPacket: 240,
            mBytesPerFrame: 0,
            mChannelsPerFrame: 2,
            mBitsPerChannel: 0,
            mReserved: 0
        )
        var created: AudioConverterRef?
        guard AudioConverterNew(&pcm, &opus, &created) == noErr, let created else { return nil }
        var rate: UInt32 = 128_000
        _ = AudioConverterSetProperty(created, kAudioConverterEncodeBitRate, UInt32(MemoryLayout<UInt32>.size), &rate)
        converter = created
    }

    deinit {
        AudioConverterDispose(converter)
    }

    func nextTonePacket(hz: Float = 440, amplitude: Float = 0.35) -> Data? {
        var samples = [Float](repeating: 0, count: 240 * 2)
        for idx in 0 ..< 240 {
            let val = amplitude * sinf(2 * .pi * hz * Float(sampleCursor + idx) / 48000)
            samples[idx * 2] = val
            samples[idx * 2 + 1] = val
        }
        sampleCursor += 240
        var desc = AudioStreamPacketDescription()
        var packets: UInt32 = 1
        let status: OSStatus = samples.withUnsafeBytes { raw in
            inputBox.ptr = raw.baseAddress.map(UnsafeMutableRawPointer.init(mutating:))
            inputBox.byteCount = UInt32(raw.count)
            inputBox.delivered = false
            return scratch.withUnsafeMutableBytes { outRaw in
                var list = AudioBufferList(
                    mNumberBuffers: 1,
                    mBuffers: AudioBuffer(mNumberChannels: 2, mDataByteSize: UInt32(outRaw.count), mData: outRaw.baseAddress)
                )
                return AudioConverterFillComplexBuffer(
                    converter,
                    Self.provide,
                    Unmanaged.passUnretained(inputBox).toOpaque(),
                    &packets,
                    &list,
                    &desc
                )
            }
        }
        guard status == noErr || status == InputBox.drained, packets == 1, desc.mDataByteSize > 0 else { return nil }
        let start = Int(desc.mStartOffset)
        return Data(scratch[start ..< (start + Int(desc.mDataByteSize))])
    }
}

final class ScreenOpusProbeTests: XCTestCase {

    /// Empirical probe documenting macOS `AudioToolbox` 5 ms Opus behavior:
    /// `kAudioFormatOpus` with `mFramesPerPacket = 240` @ 48 kHz stereo encodes
    /// CELT-only FB 5 ms stereo (`TOC = 0xEC`) and decodes packet 0 -> 120 frames
    /// (after 2.5 ms CELT priming lookahead) and steady-state packets -> 240 frames.
    func testAudioToolbox5msOpusRoundTripAndPriming() throws {
        let encoder = try XCTUnwrap(FiveMsOpusTestEncoder())
        let decoder = try XCTUnwrap(ScreenOpusDecoder())

        var frameCounts: [Int] = []
        var peakRms: Float = 0
        for _ in 0 ..< 10 {
            let packet = try XCTUnwrap(encoder.nextTonePacket())
            XCTAssertEqual(packet.first, 0xEC, "5 ms stereo CELT-only FB TOC byte")
            let pcm = decoder.decode(packet)
            frameCounts.append(pcm.count / 2)
            let rms = sqrtf(pcm.reduce(0) { $0 + $1 * $1 } / Float(max(1, pcm.count)))
            peakRms = max(peakRms, rms)
        }
        XCTAssertEqual(frameCounts.first, 120, "first decoded packet strips 2.5 ms (120-frame) CELT priming")
        XCTAssertEqual(frameCounts.last, 240, "steady-state 5 ms packets emit 240 stereo frames")
        XCTAssertGreaterThan(peakRms, 0.15, "440 Hz tone survives 5 ms Opus round trip")
    }

    func testScreenAudioPlayerRecoversRedundantPacketAndSignalsUnplug() throws {
        let encoder = try XCTUnwrap(FiveMsOpusTestEncoder())
        let packets = try (0 ..< 6).map { _ in try XCTUnwrap(encoder.nextTonePacket()) }

        var capturedPort: FakeScreenAudioPort?
        let routeMonitor = FakeOutputRouteMonitor()
        let player = ScreenAudioPlayer(
            outputFactory: { ring in
                let port = FakeScreenAudioPort(render: { ring.read(into: $0, count: $1 * ring.channels) })
                capturedPort = port
                return port
            },
            routeMonitor: routeMonitor
        )
        let unplugExpectation = expectation(description: "output unplug callback fires")
        XCTAssertTrue(player.start { unplugExpectation.fulfill() })
        defer { player.stop() }

        enqueueRedundantSequence(packets, onto: player)
        let deadline = Date().addingTimeInterval(2.0)
        while player.counters.decoded < 5, Date() < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.01))
        }
        XCTAssertEqual(player.counters.decoded, 5)
        XCTAssertEqual(player.counters.redundantRecovered, 1)
        XCTAssertEqual(player.counters.concealed, 0)

        let port = try XCTUnwrap(capturedPort)
        let pulled = port.pull(frames: 480)
        let rms = sqrtf(pulled.reduce(0) { $0 + $1 * $1 } / Float(pulled.count))
        XCTAssertGreaterThan(rms, 0.05, "audio ring plays decoded 5 ms stereo PCM")

        routeMonitor.simulateUnplug()
        wait(for: [unplugExpectation], timeout: 1.0)
    }

    private func enqueueRedundantSequence(_ packets: [Data], onto player: ScreenAudioPlayer) {
        player.enqueue(
            ScreenAudioPacket(flags: [], seq: 1, sendTimeUs: 5000, captureAgeUs: 0, primary: packets[0], previous: nil)
        )
        player.enqueue(
            ScreenAudioPacket(
                flags: .redundant,
                seq: 3,
                sendTimeUs: 15000,
                captureAgeUs: 0,
                primary: packets[2],
                previous: packets[1]
            )
        )
        for idx in 3 ..< packets.count {
            player.enqueue(
                ScreenAudioPacket(
                    flags: [],
                    seq: UInt32(idx + 1),
                    sendTimeUs: UInt32((idx + 1) * 5000),
                    captureAgeUs: 0,
                    primary: packets[idx],
                    previous: nil
                )
            )
        }
    }
}
