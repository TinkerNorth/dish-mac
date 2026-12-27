// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.
//
// End-to-end loopback test verifying D-95 additive `VIDEO` (`capture10us`,
// `encode10us`, `HDR10` flag), `CURSOR` (`0x07`), `PONG` RTT, and Metal
// render-time propagation into `ScreenMediaSession.perStageTelemetrySnapshot()`.

import CryptoKit
import Darwin
import DishCore
import Foundation
import XCTest
@testable import DishEngine

final class ScreenPerStageTelemetryLiveTests: XCTestCase {

    func testPerStageTelemetryPopulatesFromWireCaptureEncodeHdr10AndPong() throws {
        let keyframe = try XCTUnwrap(AnnexBTestEncoder.encodeFrames(codec: .h264, width: 320, height: 180, count: 1).first)
        let (host, socket, session) = try makeTelemetryRig()
        defer {
            session.stop()
            socket.close()
        }
        session.start()
        session.frameMailbox.recordRenderDurationUs(420)

        let clientAddr = try performPingPong(host: host)
        let cursor = ScreenCursorPacket(flags: .visible, shapeGen: 1, x: 100, y: 200, hotspotX: 0, hotspotY: 0)
        host.sendPlaintext(ScreenWire.encodeCursor(cursor), to: clientAddr)
        try sendTelemetryKeyframe(host: host, clientAddr: clientAddr, keyframe: keyframe)

        let deadline = Date().addingTimeInterval(5.0)
        while !session.telemetrySnapshot().hasFirstPicture, Date() < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.01))
        }
        assertPerStageTelemetry(session.perStageTelemetrySnapshot(encoderName: "Test NVENC"))
    }

    private func makeTelemetryRig() throws -> (LoopbackMediaHost, MediaUdpSocket, ScreenMediaSession) {
        let pairingKeyData = Data(repeating: 0x42, count: 32)
        let streamSalt = Data(repeating: 0x11, count: 16)
        let viewerSalt = Data(repeating: 0x22, count: 16)
        let streamId: UInt32 = 0x3333_4444
        let upKey = MediaCrypto.deriveMediaKey(
            pairingKey: pairingKeyData,
            streamSalt: streamSalt,
            viewerSalt: viewerSalt,
            streamId: streamId,
            direction: .up
        )
        let downKey = MediaCrypto.deriveMediaKey(
            pairingKey: pairingKeyData,
            streamSalt: streamSalt,
            viewerSalt: viewerSalt,
            streamId: streamId,
            direction: .down
        )
        let host = try LoopbackMediaHost(streamId: streamId, clientToHostKey: upKey, hostToClientKey: downKey, aead: .aes256gcm)
        let socket = try XCTUnwrap(MediaUdpSocket())
        let offer = makeTelemetryOffer(streamId: streamId, port: host.port, streamSalt: streamSalt, viewerSalt: viewerSalt)
        let session = try XCTUnwrap(
            ScreenMediaSession(
                offer: offer,
                hostAddress: "127.0.0.1",
                pairingKeyData: pairingKeyData,
                viewerSalt: viewerSalt,
                socket: socket,
                audioPlayerFactory: { channels in
                    ScreenAudioPlayer(channels: channels, outputFactory: { _ in nil }, routeMonitor: NoopTelemetryRouteMonitor())
                }
            )
        )
        return (host, socket, session)
    }

    private func makeTelemetryOffer(
        streamId: UInt32,
        port: UInt16,
        streamSalt: Data,
        viewerSalt: Data
    ) -> ScreenStreamOffer {
        ScreenStreamOffer(
            id: streamId,
            port: port,
            salt: hexEncodeLower(streamSalt),
            viewerTag: MediaCrypto.viewerTagHex(viewerSalt: viewerSalt),
            aead: .aes256gcm,
            video: ScreenVideoStreamSpec(
                codec: .h264,
                width: 320,
                height: 180,
                fps: 60,
                hdr: .sdr,
                displayMode: .virtualDriverEncode,
                virtualRefreshHz: 120
            ),
            audio: ScreenAudioStreamSpec(soundStrategy: .virtualSink),
            telemetry: ScreenStreamTelemetryDto(
                displayMode: .virtualDriverEncode,
                strategyActive: .virtualDriverEncode,
                soundStrategyActive: .virtualSink,
                encoderName: "Test NVENC",
                softwareEncoder: false
            )
        )
    }

    private func performPingPong(host: LoopbackMediaHost) throws -> sockaddr_in {
        let firstMsg = try XCTUnwrap(host.receiveOne(timeoutSeconds: 3.0))
        XCTAssertEqual(firstMsg.plaintext.first, ScreenMessageKind.ping.rawValue)
        let seq = ScreenWire.u32BE(firstMsg.plaintext, at: 4)
        let clientTime = ScreenWire.u64BE(firstMsg.plaintext, at: 8)
        let pong = ScreenWire.encodePong(
            ScreenPongPacket(seq: seq, clientTimeUs: clientTime, hostReceiveUs: 100, hostSendUs: 120)
        )
        host.sendPlaintext(pong, to: firstMsg.from)
        return firstMsg.from
    }

    private func sendTelemetryKeyframe(host: LoopbackMediaHost, clientAddr: sockaddr_in, keyframe: [UInt8]) throws {
        let flight = try XCTUnwrap(ShardRebuild.flightShards(frame: Data(keyframe), shardLimit: 1140, parityShards: 0))
        for idx in 0 ..< flight.shards.count {
            let packet = ScreenVideoPacket(
                flags: [.keyframe, .hdr10],
                capture10us: 62,
                frame: 1,
                refFrame: 0,
                frameBytes: UInt32(keyframe.count),
                dataShards: UInt16(flight.plan.dataShards),
                parityShards: 0,
                shard: UInt16(idx),
                encode10us: 115,
                sendTimeUs: 10000,
                captureAgeUs: 1950,
                payload: flight.shards[idx]
            )
            host.sendPlaintext(ScreenWire.encodeVideo(packet), to: clientAddr)
        }
    }

    private func assertPerStageTelemetry(_ stage: ScreenTelemetrySnapshot) {
        XCTAssertEqual(stage.captureUs, 620)
        XCTAssertEqual(stage.encodeUs, 1150)
        XCTAssertEqual(stage.hostQueueUs, 180)
        XCTAssertTrue(stage.hdrActive)
        XCTAssertEqual(stage.hdr, .hdr10)
        XCTAssertEqual(stage.codec, .h264)
        XCTAssertEqual(stage.displayMode, .virtualDriverEncode)
        XCTAssertEqual(stage.strategyActive, .virtualDriverEncode)
        XCTAssertEqual(stage.soundStrategyActive, .virtualSink)
        XCTAssertEqual(stage.virtualRefreshHz, 120)
        XCTAssertEqual(stage.renderUs, 420)
        XCTAssertEqual(stage.encoderName, "Test NVENC")
        XCTAssertFalse(stage.softwareEncoder)
    }

    func testDrainDecodeCompletionsDropsStaleGenerationFromRetiredDecoder() throws {
        let socket = try XCTUnwrap(MediaUdpSocket())
        defer { socket.close() }
        let session = try makeTelemetryTestSession(socket: socket, streamId: 778)
        let currentGen = try XCTUnwrap(session.videoDecoder?.currentGeneration)
        let nowUs = MediaUdpSocket.monotonicNowUs()

        // Stale `.decoded` event from a retired/reset decoder generation must be dropped.
        let staleEvent = makeDecodedEvent(
            generation: currentGen - 1,
            frame: 1,
            nowUs: nowUs,
            decodeUs: 500,
            width: 640,
            height: 360
        )
        session.completions.push(staleEvent)
        session.drainDecodeCompletions(nowUs: nowUs, streamNowUs: 2000)
        XCTAssertFalse(session.telemetrySnapshot().hasFirstPicture)
        XCTAssertEqual(session.telemetrySnapshot().width, 1920)
        XCTAssertEqual(session.frameStore.ackFrame, 0)

        // Matching generation is applied and publishes metrics before `hasFirstPicture`.
        let liveEvent = makeDecodedEvent(
            generation: currentGen,
            frame: 2,
            nowUs: nowUs,
            decodeUs: 850,
            width: 2560,
            height: 1440
        )
        session.completions.push(liveEvent)
        session.drainDecodeCompletions(nowUs: nowUs, streamNowUs: 2000)
        let telemetry = session.telemetrySnapshot()
        XCTAssertTrue(telemetry.hasFirstPicture)
        XCTAssertEqual(telemetry.width, 2560)
        XCTAssertEqual(telemetry.height, 1440)
        XCTAssertEqual(session.frameStore.ackFrame, 2)
        XCTAssertEqual(session.perStageTelemetrySnapshot().clientDecodeUs, 850)
    }

    private func makeTelemetryTestSession(socket: MediaUdpSocket, streamId: UInt32) throws -> ScreenMediaSession {
        let pairingKeyData = Data(repeating: 0x33, count: 32)
        let streamSalt = Data(repeating: 0x44, count: 16)
        let viewerSalt = Data(repeating: 0x55, count: 16)
        let offer = ScreenStreamOffer(
            id: streamId,
            port: socket.localPort,
            salt: hexEncodeLower(streamSalt),
            viewerTag: MediaCrypto.viewerTagHex(viewerSalt: viewerSalt),
            aead: .aes256gcm,
            video: ScreenVideoStreamSpec(codec: .hevc, width: 1920, height: 1080, fps: 60),
            audio: nil,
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
                audioPlayerFactory: { channels in
                    ScreenAudioPlayer(channels: channels, routeMonitor: NoopTelemetryRouteMonitor())
                }
            )
        )
    }

    private func makeDecodedEvent(
        generation: Int64,
        frame: UInt32,
        nowUs: UInt64,
        decodeUs: Int,
        width: Int,
        height: Int
    ) -> DecodeCompletionEvent {
        .decoded(
            generation: generation,
            frame: frame,
            completeAtUs: 1000,
            outputAtUs: nowUs,
            decodeUs: decodeUs,
            sendTimeUs: 1000,
            captureAgeUs: 100,
            width: width,
            height: height
        )
    }
}

private final class NoopTelemetryRouteMonitor: ScreenOutputRouteMonitoring {
    func start(onOutputLost _: @escaping @Sendable () -> Void) {}
    func stop() {}
}
