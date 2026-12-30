// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.
//
// End-to-end loopback UDP media-lane tests for `ScreenMediaSession`.

import CryptoKit
import Darwin
import DishCore
import Foundation
import XCTest
@testable import DishEngine

final class LoopbackMediaHost {
    let fd: Int32
    let port: UInt16
    let streamId: UInt32
    let clientToHostKey: SymmetricKey
    let hostToClientKey: SymmetricKey
    let aead: MediaAead
    private var sendPacketNumber: UInt64 = 0

    init(
        streamId: UInt32,
        clientToHostKey: SymmetricKey,
        hostToClientKey: SymmetricKey,
        aead: MediaAead
    ) throws {
        let sock = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
        XCTAssertGreaterThanOrEqual(sock, 0)
        var addr = sockaddr_in()
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_addr.s_addr = inet_addr("127.0.0.1")
        addr.sin_port = 0
        let bound = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.bind(sock, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        XCTAssertEqual(bound, 0)
        var actual = sockaddr_in()
        var len = socklen_t(MemoryLayout<sockaddr_in>.size)
        _ = withUnsafeMutablePointer(to: &actual) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.getsockname(sock, $0, &len)
            }
        }
        var tv = timeval(tv_sec: 0, tv_usec: 100_000)
        _ = setsockopt(sock, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        fd = sock
        port = UInt16(bigEndian: actual.sin_port)
        self.streamId = streamId
        self.clientToHostKey = clientToHostKey
        self.hostToClientKey = hostToClientKey
        self.aead = aead
    }

    deinit {
        Darwin.close(fd)
    }

    func receiveOne(timeoutSeconds: TimeInterval = 2.0) -> (plaintext: Data, from: sockaddr_in)? {
        let deadline = Date().addingTimeInterval(timeoutSeconds)
        var buf = [UInt8](repeating: 0, count: 2048)
        while Date() < deadline {
            var from = sockaddr_in()
            var len = socklen_t(MemoryLayout<sockaddr_in>.size)
            let count = buf.withUnsafeMutableBytes { raw in
                withUnsafeMutablePointer(to: &from) { ptr in
                    ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                        Darwin.recvfrom(fd, raw.baseAddress, raw.count, 0, $0, &len)
                    }
                }
            }
            if count > 0 {
                let opened = buf.withUnsafeBytes { raw in
                    try? MediaCrypto.openDatagram(
                        UnsafeRawBufferPointer(rebasing: raw[..<count]),
                        aead: aead,
                        key: clientToHostKey,
                        expectedStreamId: streamId
                    )
                }
                if let (_, inner) = opened {
                    return (inner, from)
                }
            }
        }
        return nil
    }

    @discardableResult
    func sendPlaintext(_ plaintext: Data, to dest: sockaddr_in) -> Int {
        let pkt = sendPacketNumber
        sendPacketNumber &+= 1
        guard let sealed = try? MediaCrypto.sealDatagram(
            aead: aead,
            key: hostToClientKey,
            streamId: streamId,
            packetNumber: pkt,
            inner: plaintext
        ) else { return 0 }
        var addr = dest
        _ = sealed.withUnsafeBytes { raw in
            withUnsafePointer(to: &addr) { ptr in
                ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    Darwin.sendto(fd, raw.baseAddress, raw.count, 0, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
        }
        return sealed.count
    }
}

final class ScreenMediaSessionLiveTests: XCTestCase {

    func testLoopbackHandshakeProbeRsRecoveryDecodeAndEnd() throws {
        let keyframe = try XCTUnwrap(AnnexBTestEncoder.encodeFrames(codec: .h264, width: 320, height: 180, count: 1).first)
        let pairingKeyData = Data(repeating: 0x42, count: 32)
        let streamSalt = Data(repeating: 0x11, count: 16)
        let viewerSalt = Data(repeating: 0x22, count: 16)
        let streamId: UInt32 = 0x1234_5678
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
        defer { socket.close() }

        let endedExp = expectation(description: "END takenOver received")
        let endLock = TestLockedBox<ScreenEndReason?>(nil)
        let session = try makeVideoSession(
            hostPort: host.port,
            streamId: streamId,
            streamSalt: streamSalt,
            viewerSalt: viewerSalt,
            pairingKeyData: pairingKeyData,
            socket: socket,
            onEnded: { reason in
                endLock.set(reason)
                endedExp.fulfill()
            }
        )
        session.start()
        defer { session.stop() }

        let clientAddr = try performPingPong(host: host)
        verifyProbeAck(host: host, clientAddr: clientAddr)
        try verifyRsRecoveryAndDecode(host: host, clientAddr: clientAddr, keyframe: keyframe, session: session)
        verifyIdleAndEnd(host: host, clientAddr: clientAddr, session: session, endedExp: endedExp, endLock: endLock)
    }

    func testDynamicVideoAttachAndDetachOnLiveKeepStreamAndCaptureToDisplayLatency() throws {
        let keyframe = try XCTUnwrap(AnnexBTestEncoder.encodeFrames(codec: .h264, width: 320, height: 180, count: 1).first)
        let pairingKeyData = Data(repeating: 0x42, count: 32)
        let streamSalt = Data(repeating: 0x11, count: 16)
        let viewerSalt = Data(repeating: 0x22, count: 16)
        let streamId: UInt32 = 0x2222_3333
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
        defer { socket.close() }

        let session = try makeAudioOnlySession(
            hostPort: host.port,
            streamId: streamId,
            streamSalt: streamSalt,
            viewerSalt: viewerSalt,
            pairingKeyData: pairingKeyData,
            socket: socket
        )
        session.start()
        defer { session.stop() }
        XCTAssertFalse(session.hasVideo)

        let clientAddr = try performZeroOffsetPingPong(host: host)
        XCTAssertNil(session.telemetrySnapshot().latencyMs)

        try verifyDynamicAttachAndLatency(host: host, clientAddr: clientAddr, keyframe: keyframe, session: session)
        verifyDynamicDetachZeroesReport(host: host, session: session)
    }

    private func makeAudioOnlySession(
        hostPort: UInt16,
        streamId: UInt32,
        streamSalt: Data,
        viewerSalt: Data,
        pairingKeyData: Data,
        socket: MediaUdpSocket
    ) throws -> ScreenMediaSession {
        let offer = ScreenStreamOffer(
            id: streamId,
            port: hostPort,
            salt: hexEncodeLower(streamSalt),
            viewerTag: MediaCrypto.viewerTagHex(viewerSalt: viewerSalt),
            aead: .aes256gcm,
            video: nil,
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
                audioPlayerFactory: { channels in
                    ScreenAudioPlayer(channels: channels, outputFactory: { _ in nil }, routeMonitor: NoopLiveRouteMonitor())
                }
            )
        )
    }

    private func performZeroOffsetPingPong(host: LoopbackMediaHost) throws -> sockaddr_in {
        let pingMsg = try XCTUnwrap(host.receiveOne(timeoutSeconds: 3.0))
        XCTAssertEqual(pingMsg.plaintext.first, ScreenMessageKind.ping.rawValue)
        let pingSeq = ScreenWire.u32BE(pingMsg.plaintext, at: 4)
        let clientTime = ScreenWire.u64BE(pingMsg.plaintext, at: 8)
        let pong = ScreenWire.encodePong(
            ScreenPongPacket(seq: pingSeq, clientTimeUs: clientTime, hostReceiveUs: clientTime, hostSendUs: clientTime)
        )
        host.sendPlaintext(pong, to: pingMsg.from)
        return pingMsg.from
    }

    private func verifyDynamicAttachAndLatency(
        host: LoopbackMediaHost,
        clientAddr: sockaddr_in,
        keyframe: [UInt8],
        session: ScreenMediaSession
    ) throws {
        session.updateTracks(
            video: ScreenVideoStreamSpec(codec: .h264, width: 320, height: 180, fps: 60),
            audioEnabled: true
        )
        XCTAssertTrue(session.hasVideo)

        let nowStreamUs = MediaUdpSocket.monotonicNowUs() &- session.createdAtUs
        let flight = try XCTUnwrap(ShardRebuild.flightShards(frame: Data(keyframe), shardLimit: 1140, parityShards: 0))
        for idx in 0 ..< flight.shards.count {
            let packet = ScreenVideoPacket(
                flags: .keyframe,
                frame: 1,
                refFrame: 0,
                frameBytes: UInt32(keyframe.count),
                dataShards: UInt16(flight.plan.dataShards),
                parityShards: 0,
                shard: UInt16(idx),
                sendTimeUs: UInt32(truncatingIfNeeded: nowStreamUs),
                captureAgeUs: 15000,
                payload: flight.shards[idx]
            )
            host.sendPlaintext(ScreenWire.encodeVideo(packet), to: clientAddr)
        }

        let deadline = Date().addingTimeInterval(5.0)
        while !session.telemetrySnapshot().hasFirstPicture, Date() < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.01))
        }
        let snap = session.telemetrySnapshot()
        XCTAssertTrue(snap.hasFirstPicture, "dynamically attached video must decode frames")
        let latencyMs = try XCTUnwrap(snap.latencyMs)
        XCTAssertGreaterThanOrEqual(latencyMs, 14, "latency must reflect capture-to-display (~15 ms), not 0 ms half-RTT")
    }

    private func verifyDynamicDetachZeroesReport(host: LoopbackMediaHost, session: ScreenMediaSession) {
        session.updateTracks(video: nil, audioEnabled: true)
        XCTAssertFalse(session.hasVideo)

        var sawZeroedReport = false
        let deadline = Date().addingTimeInterval(2.0)
        while !sawZeroedReport, Date() < deadline {
            if let reply = host.receiveOne(timeoutSeconds: 0.5),
               let report = ScreenWire.decodeReport(reply.plaintext),
               report.ackFrame == 0,
               report.highestFrame == 0,
               report.flags.isEmpty
            {
                sawZeroedReport = true
            }
        }
        XCTAssertTrue(sawZeroedReport, "detaching video must restore zeroed sound-only REPORT frame fields")
    }

    private func makeVideoSession(
        hostPort: UInt16,
        streamId: UInt32,
        streamSalt: Data,
        viewerSalt: Data,
        pairingKeyData: Data,
        socket: MediaUdpSocket,
        onEnded: @escaping @Sendable (ScreenEndReason) -> Void
    ) throws -> ScreenMediaSession {
        let offer = ScreenStreamOffer(
            id: streamId,
            port: hostPort,
            salt: hexEncodeLower(streamSalt),
            viewerTag: MediaCrypto.viewerTagHex(viewerSalt: viewerSalt),
            aead: .aes256gcm,
            video: ScreenVideoStreamSpec(codec: .h264, width: 320, height: 180, fps: 60),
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
                callbacks: ScreenMediaCallbacks(onEnded: onEnded)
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

    private func verifyProbeAck(host: LoopbackMediaHost, clientAddr: sockaddr_in) {
        let probeToken = Data([0xAA, 0xBB, 0xCC, 0xDD, 0xEE, 0xFF, 0x11, 0x22])
        let probe = ScreenWire.encodeProbe(probeId: 7, token: probeToken, datagramBytes: 1472)
        XCTAssertEqual(host.sendPlaintext(probe, to: clientAddr), 1472)

        var sawProbeAck = false
        let deadline = Date().addingTimeInterval(2.0)
        while !sawProbeAck, Date() < deadline {
            if let reply = host.receiveOne(timeoutSeconds: 0.5), reply.plaintext.first == ScreenMessageKind.probeAck.rawValue {
                XCTAssertEqual((UInt16(reply.plaintext[2]) << 8) | UInt16(reply.plaintext[3]), 7)
                XCTAssertEqual((UInt16(reply.plaintext[4]) << 8) | UInt16(reply.plaintext[5]), 1472)
                XCTAssertEqual(Data(reply.plaintext[6 ..< 14]), probeToken)
                sawProbeAck = true
            }
        }
        XCTAssertTrue(sawProbeAck, "expected PROBE_ACK echoing 1472 bytes and token")
    }

    private func verifyRsRecoveryAndDecode(
        host: LoopbackMediaHost,
        clientAddr: sockaddr_in,
        keyframe: [UInt8],
        session: ScreenMediaSession
    ) throws {
        let parityCount = 2
        let flight = try XCTUnwrap(
            ShardRebuild.flightShards(frame: Data(keyframe), shardLimit: 512, parityShards: parityCount)
        )
        let plan = flight.plan
        // Drop data shard 0 and rely on RS parity to rebuild the frame.
        for idx in 1 ..< flight.shards.count {
            let packet = ScreenVideoPacket(
                flags: .keyframe,
                frame: 1,
                refFrame: 0,
                frameBytes: UInt32(keyframe.count),
                dataShards: UInt16(plan.dataShards),
                parityShards: UInt16(parityCount),
                shard: UInt16(idx),
                sendTimeUs: 10000,
                captureAgeUs: 1000,
                payload: flight.shards[idx]
            )
            host.sendPlaintext(ScreenWire.encodeVideo(packet), to: clientAddr)
        }

        var ackedFrameOne = false
        let deadline = Date().addingTimeInterval(5.0)
        while !ackedFrameOne, Date() < deadline {
            if let reply = host.receiveOne(timeoutSeconds: 0.5),
               let report = ScreenWire.decodeReport(reply.plaintext),
               report.ackFrame == 1
            {
                ackedFrameOne = true
            }
        }
        XCTAssertTrue(ackedFrameOne, "expected REPORT with ackFrame == 1 after RS rebuild + VT decode")
        XCTAssertTrue(session.telemetrySnapshot().hasFirstPicture)
        XCTAssertNotNil(session.frameMailbox.takeLatest(), "decoded IOSurface CVPixelBuffer delivered to Metal mailbox")
    }

    private func verifyIdleAndEnd(
        host: LoopbackMediaHost,
        clientAddr: sockaddr_in,
        session: ScreenMediaSession,
        endedExp: XCTestExpectation,
        endLock: TestLockedBox<ScreenEndReason?>
    ) {
        let idle = ScreenWire.encodeIdle(ScreenIdlePacket(state: .captureBlocked, newestFrame: 1, sendTimeUs: 20000))
        host.sendPlaintext(idle, to: clientAddr)
        let deadline = Date().addingTimeInterval(2.0)
        while !session.telemetrySnapshot().isCaptureBlocked, Date() < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.01))
        }
        XCTAssertTrue(session.telemetrySnapshot().isCaptureBlocked)

        host.sendPlaintext(ScreenWire.encodeEnd(reason: ScreenEndReason.takenOver.rawValue), to: clientAddr)
        wait(for: [endedExp], timeout: 2.0)
        XCTAssertEqual(endLock.get(), .takenOver)
    }
}

private final class NoopLiveRouteMonitor: ScreenOutputRouteMonitoring {
    func start(onOutputLost _: @escaping @Sendable () -> Void) {}
    func stop() {}
}
