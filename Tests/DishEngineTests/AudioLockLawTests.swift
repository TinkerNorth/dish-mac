// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import CoreAudio
import DishCore
import DishKernelProbes
import Foundation
import XCTest
@testable import DishEngine

/// Lock-law verification for the Core Audio real-time audio hot threads
/// (`.audioDecode` output render and `.audioCapture` mic input push) wired
/// end-to-end through `ControllerAudioEngine` and a live `WifiConnection` +
/// `SatelliteClient` loopback socket: zero tracked locks under `-DLOCK_STATS`.
@MainActor
final class AudioLockLawTests: XCTestCase {

    #if LOCK_STATS
    func testEachAudioHotThreadTakesNoLocks() throws {
        let run = try runTheAudioHotPaths()
        XCTAssertGreaterThan(run.speakerPlayed, 0, "speaker frames decoded and rendered")
        XCTAssertGreaterThan(run.hapticPlayed, 0, "haptic frames decoded and rendered")
        XCTAssertGreaterThan(run.micArrivals, 0, "microphone windows reached the live loopback satellite")
        let snapshot = run.snapshot
        XCTAssertEqual(snapshot.acquired(by: .audioDecode), [], "AudioDecode must take zero locks")
        XCTAssertEqual(snapshot.acquired(by: .audioCapture), [], "AudioCapture must take zero locks")
        XCTAssertEqual(snapshot.acquired(by: .send), [], "Send thread must take zero locks while sending mic audio")
        XCTAssertEqual(Set(snapshot.blocking.keys.map { "\($0.first) > \($0.second)" }), [], "no locks held across blocking calls")
        XCTAssertEqual(Set(snapshot.edges.keys.map { "\($0.first) > \($0.second)" }), [], "no nested locks on audio paths")
    }

    private struct AudioRun {
        let snapshot: LockStatsSnapshot
        let speakerPlayed: Int
        let hapticPlayed: Int
        let micArrivals: Int
    }

    private func runTheAudioHotPaths() throws -> AudioRun {
        let satellite = try LoopbackSatellite(capacity: 4096)
        satellite.start()
        let (conn, client) = makeLoopbackConnection(satellite: satellite)
        defer { conn.markDisconnected() }

        let fakePorts = LawAudioPortFactory()
        let engine = ControllerAudioEngine(ports: fakePorts, ticker: ManualTicker())
        bindFullAudioRoute(engine: engine, conn: conn)
        let outputRender = try LawRenderBox(XCTUnwrap(fakePorts.outputRender))
        let inputCapture = try LawCaptureBox(XCTUnwrap(fakePorts.inputCapture))
        let padHandlers = try XCTUnwrap(conn.padAudio.handlers(for: 0))

        let stereoEncoder = try XCTUnwrap(OpusEncoder(channels: 2, bitrate: AudioWire.speakerBitrate))
        let stereoTone = (0 ..< AudioWire.samplesPerChannel * 2).map { 0.25 * sinf(2 * .pi * 440 * Float($0 / 2) / 48000) }
        let opusPacket = try XCTUnwrap(stereoEncoder.encode(stereoTone))
        let monoTone = (0 ..< AudioWire.samplesPerChannel).map { 0.25 * sinf(2 * .pi * 440 * Float($0) / 48000) }

        resetLockStats()
        let group = DispatchGroup()
        let stop = AtomicBool(false)
        startReceiveAudioEnqueuer(handlers: padHandlers, opusPacket: opusPacket, group: group)
        startAudioDecodeRenderer(render: outputRender, stop: stop, group: group)
        startAudioCapturePusher(capture: inputCapture, monoTone: monoTone, stop: stop, group: group)

        XCTAssertEqual(group.wait(timeout: .now() + 60), .success, "audio hot-path producers finished")
        Thread.sleep(forTimeInterval: 0.3)
        client.flushSends()
        let snapshot = lockStatsSnapshot()
        let counters = engine.counters(for: "pad-0") ?? AudioCounters()
        engine.apply([])
        let arrivals = satellite.stop()
        let micArrivals = arrivals.filter { $0.msgType == ProtocolConstants.msgMicAudio }.count
        return AudioRun(
            snapshot: snapshot,
            speakerPlayed: counters.speakerPlayed,
            hapticPlayed: counters.hapticPlayed,
            micArrivals: micArrivals
        )
    }

    private func makeLoopbackConnection(satellite: LoopbackSatellite) -> (WifiConnection, SatelliteClient) {
        let server = DiscoveredServer(name: "Loopback", ip: "127.0.0.1", udpPort: Int(satellite.port), machineId: "audio-law")
        let conn = WifiConnection(id: server.id, server: server)
        conn.markConnecting()
        let client = SatelliteClient()
        XCTAssertTrue(client.setConnectionParams(
            host: "127.0.0.1",
            udpPort: satellite.port,
            token: satellite.token,
            sessionKey: satellite.key
        ))
        conn.markConnected(client: client, connectionId: "audio-law", epoch: 1, hooks: SessionHooks())
        return (conn, client)
    }

    private func bindFullAudioRoute(engine: ControllerAudioEngine, conn: WifiConnection) {
        let route = PadAudioFunction(
            device: AudioDeviceFacts(
                id: 77,
                uid: "law-pad",
                name: "DualSense Wireless Controller",
                isUSB: true,
                inputChannels: 1,
                outputChannels: 4
            ),
            family: .dualSense
        )
        let facts = AudioFacts(
            routeMic: true,
            routeSpeaker: true,
            routeHapticLanes: true,
            micOn: true,
            speakerOn: true,
            host: HostAudioVerdict(mic: true, speaker: true, hapticAudio: true),
            live: true,
            micPermitted: true,
            muted: false
        )
        engine.apply([AudioBinding(slotId: "pad-0", connection: conn, controllerIndex: 0, route: route, facts: facts)])
    }

    private func startReceiveAudioEnqueuer(handlers: PadAudioHandlers, opusPacket: Data, group: DispatchGroup) {
        group.enter()
        startAudioThread {
            ThreadRole.receive.enterThread()
            for seq in UInt16(0) ..< 120 {
                handlers.speaker(AudioFrame(controllerIndex: 0, seq: seq, opus: opusPacket))
                handlers.haptic(AudioFrame(controllerIndex: 0, seq: seq, opus: opusPacket))
                Thread.sleep(forTimeInterval: 0.005)
            }
            group.leave()
        }
    }

    private func startAudioDecodeRenderer(render: LawRenderBox, stop: AtomicBool, group: DispatchGroup) {
        group.enter()
        startAudioThread {
            ThreadRole.audioDecode.enterThread()
            let scratch = UnsafeMutablePointer<Float>.allocate(capacity: AudioWire.samplesPerChannel * 4)
            defer { scratch.deallocate() }
            while !stop.get() {
                render.call(scratch, AudioWire.samplesPerChannel)
                Thread.sleep(forTimeInterval: 0.005)
            }
            group.leave()
        }
    }

    private func startAudioCapturePusher(capture: LawCaptureBox, monoTone: [Float], stop: AtomicBool, group: DispatchGroup) {
        group.enter()
        startAudioThread {
            ThreadRole.audioCapture.enterThread()
            monoTone.withUnsafeBufferPointer { buf in
                guard let base = buf.baseAddress else { return }
                for _ in 0 ..< 80 {
                    capture.call(base, AudioWire.samplesPerChannel)
                    Thread.sleep(forTimeInterval: 0.005)
                }
            }
            stop.set(true)
            group.leave()
        }
    }

    private func startAudioThread(_ body: @escaping @Sendable () -> Void) {
        let thread = Thread(block: body)
        thread.qualityOfService = .userInteractive
        thread.start()
    }
    #endif
}

private final class LawRenderBox: @unchecked Sendable {
    let call: AudioRender
    init(_ call: @escaping AudioRender) {
        self.call = call
    }
}

private final class LawCaptureBox: @unchecked Sendable {
    let call: AudioCapture
    init(_ call: @escaping AudioCapture) {
        self.call = call
    }
}

private final class LawAudioPortFactory: AudioPortFactory {
    var outputRender: AudioRender?
    var inputCapture: AudioCapture?

    func makeOutput(device _: AudioObjectID, channels _: Int, render: @escaping AudioRender) -> AudioOutputPort? {
        outputRender = render
        return LawPort()
    }

    func makeInput(device _: AudioObjectID, channels _: Int, capture: @escaping AudioCapture) -> AudioInputPort? {
        inputCapture = capture
        return LawPort()
    }
}

private final class LawPort: AudioOutputPort, AudioInputPort {
    func start() -> Bool {
        true
    }

    func stop() {}
}
