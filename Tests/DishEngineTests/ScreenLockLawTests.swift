// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.
//
// Zero-lock verification for protocol-6 media threads (`ThreadRole.mediaReceive`
// and `ThreadRole.screenAudio`) under `-DLOCK_STATS`.

import CryptoKit
import DishCore
import Foundation
import XCTest
@testable import DishEngine

final class ScreenLockLawTests: XCTestCase {

    #if LOCK_STATS
    func testMediaReceiveAndScreenAudioThreadsTakeZeroTrackedLocks() throws {
        let encoder = try XCTUnwrap(FiveMsOpusTestEncoder())
        let opusPacket = try XCTUnwrap(encoder.nextTonePacket())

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
        let session = try makeAudioSession(
            streamId: streamId,
            socket: socket,
            pairingKeyData: pairingKeyData,
            streamSalt: streamSalt,
            viewerSalt: viewerSalt
        )

        resetLockStats()
        session.start()
        defer { session.stop() }

        try pumpAudioDatagrams(socket: socket, opusPacket: opusPacket, downKey: downKey, streamId: streamId)
        exerciseScreenAudioRing(opusPacket: opusPacket)

        let deadline = Date().addingTimeInterval(2.0)
        while session.telemetrySnapshot().acceptedDatagrams < 10, Date() < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.01))
        }
        XCTAssertGreaterThanOrEqual(session.telemetrySnapshot().acceptedDatagrams, 10)

        let snapshot = lockStatsSnapshot()
        XCTAssertEqual(snapshot.acquired(by: .mediaReceive), [], "mediaReceive must acquire zero tracked locks")
        XCTAssertEqual(snapshot.acquired(by: .screenAudio), [], "screenAudio must acquire zero tracked locks")
    }

    private func makeAudioSession(
        streamId: UInt32,
        socket: MediaUdpSocket,
        pairingKeyData: Data,
        streamSalt: Data,
        viewerSalt: Data
    ) throws -> ScreenMediaSession {
        let offer = ScreenStreamOffer(
            id: streamId,
            port: socket.localPort,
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
                audioPlayer: ScreenAudioPlayer(outputFactory: { _ in nil }, routeMonitor: NoopRouteMonitor())
            )
        )
    }

    private func pumpAudioDatagrams(
        socket: MediaUdpSocket,
        opusPacket: Data,
        downKey: SymmetricKey,
        streamId: UInt32
    ) throws {
        let dest = try XCTUnwrap(MediaUdpSocket.resolveIPv4(host: "127.0.0.1", port: socket.localPort))
        for seq in UInt32(1) ... 20 {
            let audio = ScreenWire.encodeAudio(
                ScreenAudioPacket(flags: [], seq: seq, sendTimeUs: 5000 * seq, captureAgeUs: 0, primary: opusPacket)
            )
            if let sealed = try? MediaCrypto.sealDatagram(
                aead: .aes256gcm,
                key: downKey,
                streamId: streamId,
                packetNumber: UInt64(seq),
                inner: audio
            ) {
                _ = sealed.withUnsafeBytes { socket.send($0, to: dest) }
            }
        }
    }

    private func exerciseScreenAudioRing(opusPacket: Data) {
        let ring = ScreenAudioRing()
        let decodedFrames = AtomicCounter()
        let audioQueue = ThreadRole.screenAudio.queue(label: "test.screenAudio.locklaw", qos: .userInteractive)
        let group = DispatchGroup()
        group.enter()
        audioQueue.async {
            defer { group.leave() }
            guard let decoder = ScreenOpusDecoder() else { return }
            for _ in 0 ..< 12 {
                decoder.decode(opusPacket) { samples in
                    decodedFrames.increment()
                    ring.write(samples)
                }
            }
            var scratch = [Float](repeating: 0, count: 480)
            scratch.withUnsafeMutableBufferPointer { buf in
                guard let base = buf.baseAddress else { return }
                for _ in 0 ..< 8 {
                    ring.read(into: base, count: 480)
                }
            }
        }
        XCTAssertEqual(group.wait(timeout: .now() + 2.0), .success)
        XCTAssertGreaterThan(decodedFrames.current(), 0)
    }
    #else
    func testScreenLockLawsNeedLockStatsBuild() throws {
        throw XCTSkip("built without LOCK_STATS; run swift test -Xswiftc -DLOCK_STATS")
    }
    #endif
}

private final class NoopRouteMonitor: ScreenOutputRouteMonitoring {
    func start(onOutputLost _: @escaping @Sendable () -> Void) {}
    func stop() {}
}
