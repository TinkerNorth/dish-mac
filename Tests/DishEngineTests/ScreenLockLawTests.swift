// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.
//
// Zero-lock verification for protocol-6 media threads (`ThreadRole.mediaReceive`,
// `ThreadRole.screenAudio`, and `ThreadRole.videoDecode`) under `-DLOCK_STATS`.

import CryptoKit
import DishCore
import Foundation
import XCTest
@testable import DishEngine

final class ScreenLockLawTests: XCTestCase {

    #if LOCK_STATS
    func testMediaReceiveScreenAudioAndVideoDecodeThreadsTakeZeroTrackedLocks() throws {
        let opusPacket = try XCTUnwrap(XCTUnwrap(FiveMsOpusTestEncoder()).nextTonePacket())
        let keyframe = try XCTUnwrap(AnnexBTestEncoder.encodeFrames(codec: .h264, width: 320, height: 180, count: 2).first)
        let pairingKeyData = Data(repeating: 0x33, count: 32)
        let streamSalt = Data(repeating: 0x44, count: 16)
        let viewerSalt = Data(repeating: 0x55, count: 16)
        let streamId: UInt32 = 99
        let downKey = MediaCrypto.deriveMediaKey(
            pairingKey: pairingKeyData,
            streamSalt: streamSalt,
            viewerSalt: viewerSalt,
            streamId: streamId,
            direction: .down
        )

        let socket = try XCTUnwrap(MediaUdpSocket())
        defer { socket.close() }
        let (player, portBox) = makeLockLawAudioPlayer()
        let session = try makeAudioVideoSession(
            streamId: streamId,
            socket: socket,
            pairingKeyData: pairingKeyData,
            streamSalt: streamSalt,
            viewerSalt: viewerSalt,
            audioPlayer: player
        )
        session.start()
        defer { session.stop() }
        let fakePort = try XCTUnwrap(portBox.get())

        resetLockStats()
        try pumpAndToggleLiveTracks(
            socket: socket,
            opusPacket: opusPacket,
            keyframe: keyframe,
            downKey: downKey,
            streamId: streamId,
            player: player,
            fakePort: fakePort,
            session: session
        )
        let snapshot = lockStatsSnapshot()
        XCTAssertEqual(snapshot.acquired(by: .mediaReceive), [], "mediaReceive must acquire zero tracked locks")
        XCTAssertEqual(snapshot.acquired(by: .screenAudio), [], "screenAudio must acquire zero tracked locks")
        XCTAssertEqual(snapshot.acquired(by: .videoDecode), [], "videoDecode must acquire zero tracked locks")
    }

    func testScreenTelemetryStoreHotPathWritesAndConcurrentReadsTakeZeroTrackedLocks() {
        let store = ScreenTelemetryStore()
        let receiveQueue = ThreadRole.mediaReceive.queue(label: "test.locklaw.telemetry.rx", qos: .userInteractive)
        let decodeQueue = ThreadRole.videoDecode.queue(label: "test.locklaw.telemetry.dec", qos: .userInteractive)
        let done = DispatchGroup()

        resetLockStats()
        done.enter()
        receiveQueue.async {
            for idx in 1 ... 500 {
                store.recordHostFrameTiming(
                    capture10us: UInt16(idx % 200),
                    encode10us: UInt16((idx * 3) % 250),
                    captureAgeUs: 5000,
                    isHdr10: idx % 2 == 0
                )
                store.recordNetworkRttUs(UInt64(idx * 10))
                store.recordJitterUs(idx)
                store.recordBitrateBps(idx * 100_000)
                store.recordLossPerMillion(idx % 50)
            }
            done.leave()
        }
        done.enter()
        decodeQueue.async {
            for idx in 1 ... 500 {
                store.recordDecodeCompleted(decodeUs: idx * 5, pipelineUs: idx * 8)
                store.recordFps(120)
                _ = store.snapshot(renderUs: 200)
            }
            done.leave()
        }
        XCTAssertEqual(done.wait(timeout: .now() + 5.0), .success)
        let snap = store.snapshot(renderUs: 200)
        XCTAssertEqual(snap.fps, 120)
        XCTAssertEqual(snap.renderUs, 200)

        let lockSnap = lockStatsSnapshot()
        XCTAssertEqual(lockSnap.acquired(by: .mediaReceive), [], "telemetry hot writes must acquire zero tracked locks")
        XCTAssertEqual(lockSnap.acquired(by: .videoDecode), [], "telemetry decode writes/reads must acquire zero tracked locks")
    }

    private func makeLockLawAudioPlayer() -> (ScreenAudioPlayer, TestLockedBox<FakeScreenAudioOutputPort?>) {
        let portBox = TestLockedBox<FakeScreenAudioOutputPort?>(nil, name: "test.locklaw.audioPort")
        let player = ScreenAudioPlayer(
            outputFactory: { ring in
                let fake = FakeScreenAudioOutputPort(render: { ring.read(into: $0, count: $1 * ring.channels) })
                portBox.set(fake)
                return fake
            },
            routeMonitor: InertOutputRouteMonitor()
        )
        return (player, portBox)
    }

    private func pumpAndToggleLiveTracks(
        socket: MediaUdpSocket,
        opusPacket: Data,
        keyframe: [UInt8],
        downKey: SymmetricKey,
        streamId: UInt32,
        player: ScreenAudioPlayer,
        fakePort: FakeScreenAudioOutputPort,
        session: ScreenMediaSession
    ) throws {
        let nextPkt = try pumpAudioDatagrams(socket: socket, opusPacket: opusPacket, downKey: downKey, streamId: streamId)
        try pumpVideoKeyframe(socket: socket, keyframe: keyframe, downKey: downKey, streamId: streamId, startPacket: nextPkt)
        awaitMediaHotPath(player: player, fakePort: fakePort, session: session)
        XCTAssertEqual(session.perStageTelemetrySnapshot().captureUs, 620)
        XCTAssertEqual(session.perStageTelemetrySnapshot().encodeUs, 1150)
        session.updateTracks(video: nil, audioEnabled: false)
        RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        session.updateTracks(
            video: ScreenVideoStreamSpec(codec: .h264, width: 320, height: 180, fps: 60),
            audioEnabled: true,
            captureStrategy: .virtual
        )
        RunLoop.current.run(until: Date().addingTimeInterval(0.05))
    }

    private func awaitMediaHotPath(
        player: ScreenAudioPlayer,
        fakePort: FakeScreenAudioOutputPort,
        session: ScreenMediaSession
    ) {
        let deadline = Date().addingTimeInterval(5.0)
        while player.counters.decoded < 10
            || !session.telemetrySnapshot().hasFirstPicture
            || fakePort.pulledCallbacks < 2,
            Date() < deadline
        {
            RunLoop.current.run(until: Date().addingTimeInterval(0.01))
        }
        XCTAssertGreaterThanOrEqual(player.counters.decoded, 10, "ScreenAudioPlayer must decode packets on screenAudio")
        XCTAssertGreaterThanOrEqual(fakePort.pulledCallbacks, 2, "audio render callback must pull PCM on screenAudio")
        XCTAssertTrue(session.telemetrySnapshot().hasFirstPicture, "RS rebuild + VideoToolbox must decode on videoDecode")
    }

    private func makeAudioVideoSession(
        streamId: UInt32,
        socket: MediaUdpSocket,
        pairingKeyData: Data,
        streamSalt: Data,
        viewerSalt: Data,
        audioPlayer: ScreenAudioPlayer
    ) throws -> ScreenMediaSession {
        let offer = ScreenStreamOffer(
            id: streamId,
            port: socket.localPort,
            salt: hexEncodeLower(streamSalt),
            viewerTag: MediaCrypto.viewerTagHex(viewerSalt: viewerSalt),
            aead: .aes256gcm,
            video: ScreenVideoStreamSpec(codec: .h264, width: 320, height: 180, fps: 60),
            audio: ScreenAudioStreamSpec(codec: "opus", channels: 2, sampleRate: 48000, frameUs: 5000),
            reportEveryFrames: 1,
            maxFrameBytes: 4_194_304
        )
        return try XCTUnwrap(
            ScreenMediaSession(
                offer: offer,
                hostAddress: "127.0.0.1",
                pairingKeyData: pairingKeyData,
                viewerSalt: viewerSalt,
                socket: socket,
                audioPlayerFactory: { _ in audioPlayer }
            )
        )
    }

    private func pumpAudioDatagrams(
        socket: MediaUdpSocket,
        opusPacket: Data,
        downKey: SymmetricKey,
        streamId: UInt32
    ) throws -> UInt64 {
        let dest = try XCTUnwrap(MediaUdpSocket.resolveIPv4(host: "127.0.0.1", port: socket.localPort))
        var pktNum: UInt64 = 1
        for seq in UInt32(1) ... 20 {
            let audio = ScreenWire.encodeAudio(
                ScreenAudioPacket(flags: [], seq: seq, sendTimeUs: 5000 * seq, captureAgeUs: 0, primary: opusPacket)
            )
            if let sealed = try? MediaCrypto.sealDatagram(
                aead: .aes256gcm,
                key: downKey,
                streamId: streamId,
                packetNumber: pktNum,
                inner: audio
            ) {
                pktNum += 1
                _ = sealed.withUnsafeBytes { socket.send($0, to: dest) }
            }
        }
        return pktNum
    }

    private func pumpVideoKeyframe(
        socket: MediaUdpSocket,
        keyframe: [UInt8],
        downKey: SymmetricKey,
        streamId: UInt32,
        startPacket: UInt64
    ) throws {
        let dest = try XCTUnwrap(MediaUdpSocket.resolveIPv4(host: "127.0.0.1", port: socket.localPort))
        var pktNum = startPacket
        let flight = try XCTUnwrap(ShardRebuild.flightShards(frame: Data(keyframe), shardLimit: 512, parityShards: 2))
        // Drop shard 0 to exercise RS parity recovery on `mediaReceive` before handing to `videoDecode`.
        for idx in 1 ..< flight.shards.count {
            let video = ScreenWire.encodeVideo(
                ScreenVideoPacket(
                    flags: .keyframe,
                    capture10us: 62,
                    frame: 1,
                    refFrame: 0,
                    frameBytes: UInt32(keyframe.count),
                    dataShards: UInt16(flight.plan.dataShards),
                    parityShards: 2,
                    shard: UInt16(idx),
                    encode10us: 115,
                    sendTimeUs: 100_000,
                    captureAgeUs: 2000,
                    payload: flight.shards[idx]
                )
            )
            if let sealed = try? MediaCrypto.sealDatagram(
                aead: .aes256gcm,
                key: downKey,
                streamId: streamId,
                packetNumber: pktNum,
                inner: video
            ) {
                pktNum += 1
                _ = sealed.withUnsafeBytes { socket.send($0, to: dest) }
            }
        }
    }
    #else
    func testScreenLockLawsNeedLockStatsBuild() throws {
        throw XCTSkip("built without LOCK_STATS; run swift test -Xswiftc -DLOCK_STATS")
    }
    #endif

    func testScreenAudioRingWriteReadAndConcurrentClearNeverCorruptsSamples() {
        let ring = ScreenAudioRing(capacityWindows: 8)
        let stop = AtomicBool(false)
        let corrupted = AtomicInt(0)
        let group = DispatchGroup()

        group.enter()
        Thread {
            let block = [Float](repeating: 0.75, count: ScreenAudioRing.windowSamples)
            while !stop.get() {
                ring.write(block)
            }
            group.leave()
        }.start()

        group.enter()
        Thread {
            for _ in 0 ..< 500 {
                ring.clear()
                Thread.sleep(forTimeInterval: 0.0005)
            }
            stop.set(true)
            group.leave()
        }.start()

        let out = UnsafeMutablePointer<Float>.allocate(capacity: ScreenAudioRing.windowSamples)
        defer { out.deallocate() }
        while !stop.get() {
            ring.read(into: out, count: ScreenAudioRing.windowSamples)
            for idx in 0 ..< ScreenAudioRing.windowSamples {
                let sample = out[idx]
                if sample != 0.0, sample != 0.75 {
                    _ = corrupted.incrementAndGet()
                    break
                }
            }
        }
        XCTAssertEqual(group.wait(timeout: .now() + 10), .success)
        XCTAssertEqual(corrupted.get(), 0, "concurrent clear() must never allow producer to overwrite samples being copied by RT consumer")
    }
}

private final class FakeScreenAudioOutputPort: ScreenAudioOutputPort, @unchecked Sendable {
    private let render: AudioRender
    private let running = AtomicBool(false)
    private let pulledCount = AtomicCounter()
    private let queue = ThreadRole.screenAudio.queue(label: "test.screenAudio.outputPort", qos: .userInteractive)

    init(render: @escaping AudioRender) {
        self.render = render
    }

    var pulledCallbacks: UInt64 {
        pulledCount.current()
    }

    func start() -> Bool {
        guard !running.getAndSet(true) else { return true }
        queue.async { [weak self] in
            var scratch = [Float](repeating: 0, count: 240 * 2)
            while let self, running.get() {
                scratch.withUnsafeMutableBufferPointer { buf in
                    guard let base = buf.baseAddress else { return }
                    render(base, 240)
                }
                pulledCount.increment()
                Thread.sleep(forTimeInterval: 0.005)
            }
        }
        return true
    }

    func stop() {
        running.set(false)
        queue.sync {}
    }
}
