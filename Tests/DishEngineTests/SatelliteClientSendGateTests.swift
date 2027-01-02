// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import CryptoKit
import Darwin
import DishCore
import XCTest
@testable import DishEngine

/// Direct calling-thread send via `TurnQueue` (`SatelliteSender`) + overflow
/// `.userInteractive` sender thread: datagrams leave in strict monotonic
/// counter order whoever sends them, a re-key never pairs one generation's key
/// with another's counter, a send the socket refuses is dropped without holding
/// up the next, a full ring drops non-blocking without stalling producers, and
/// heartbeat timing is stamped before the ping leaves (`X-20`).
final class SatelliteClientSendGateTests: XCTestCase {

    private static let senders = 4
    private static let sendsEach = 500

    func testConcurrentSendersLeaveInCounterOrder() throws {
        let (fd, port) = try bigLoopbackSocket()
        defer { close(fd) }
        let client = SatelliteClient(sendQueueCapacity: 4096)
        XCTAssertTrue(client.setConnectionParams(
            host: "127.0.0.1",
            udpPort: port,
            token: DataPlaneTestHelpers.testToken,
            sessionKey: DataPlaneTestHelpers.testKey
        ))
        defer { client.closeSocket() }
        sendConcurrently(client)
        client.flushSends()

        let counters = drain(fd).compactMap { DataPlaneTestHelpers.openUplink($0)?.counter }
        XCTAssertGreaterThan(counters.count, Self.senders * Self.sendsEach / 2, "the loopback kept most of the burst")
        XCTAssertEqual(counters, counters.sorted(), "datagrams left in counter order")
        XCTAssertEqual(Set(counters).count, counters.count, "no counter was used twice")
        XCTAssertEqual(client.sendCounter, UInt32(Self.senders * Self.sendsEach))
    }

    func testARekeyUnderConcurrentSendsNeverMixesGenerations() throws {
        let (fd, port) = try bigLoopbackSocket()
        defer { close(fd) }
        let client = SatelliteClient(sendQueueCapacity: 4096)
        XCTAssertTrue(client.setConnectionParams(
            host: "127.0.0.1",
            udpPort: port,
            token: DataPlaneTestHelpers.testToken,
            sessionKey: DataPlaneTestHelpers.testKey
        ))
        defer { client.closeSocket() }
        var keys = [DataPlaneTestHelpers.testToken: DataPlaneTestHelpers.testKey]
        for generation in 1 ... 20 {
            keys[UInt32(generation)] = SymmetricKey(data: Data(repeating: UInt8(generation), count: 32))
        }
        let rekeyed = DispatchSemaphore(value: 0)
        Thread { [keys] in
            for generation in 1 ... 20 {
                let token = UInt32(generation)
                _ = client.setConnectionParams(
                    host: "127.0.0.1",
                    udpPort: port,
                    token: token,
                    sessionKey: keys[token] ?? DataPlaneTestHelpers.testKey
                )
            }
            rekeyed.signal()
        }.start()
        sendConcurrently(client)
        XCTAssertEqual(rekeyed.wait(timeout: .now() + 30), .success)
        client.flushSends()

        var lastCounter: [UInt32: UInt32] = [:]
        for datagram in drain(fd) {
            let header = try XCTUnwrap(PacketCodec.parse(datagram)?.header)
            let key = try XCTUnwrap(keys[header.token])
            let opened = DataPlaneTestHelpers.openUplink(datagram, key: key, token: header.token)
            XCTAssertEqual(opened?.counter, header.counter, "token \(header.token) opens only under its own key")
            XCTAssertGreaterThan(header.counter, lastCounter[header.token] ?? 0, "token \(header.token) counters only rise")
            lastCounter[header.token] = header.counter
        }
    }

    func testASendTheSocketRefusesIsDroppedAndTheNextOneGoes() {
        let attempts = TestLockedBox(0)
        let client = SatelliteClient { _, _, _, _, _, _ in
            attempts.mutate { $0 += 1 }
            errno = EAGAIN
            return -1
        }
        defer { client.closeSocket() }
        XCTAssertTrue(client.setConnectionParams(
            host: "127.0.0.1",
            udpPort: 9,
            token: DataPlaneTestHelpers.testToken,
            sessionKey: DataPlaneTestHelpers.testKey
        ))
        client.sendReport(controllerIndex: 0, report: GamepadReport())
        client.sendReport(controllerIndex: 0, report: GamepadReport())
        client.flushSends()
        XCTAssertEqual(attempts.get(), 2, "each send tried once and was not retried")
        XCTAssertEqual(client.sendCounter, 2, "a dropped datagram still spent its counter")
    }

    func testFullSendRingDropsNonBlockingWithoutStallingProducers() {
        let hold = DispatchSemaphore(value: 0)
        let entered = DispatchSemaphore(value: 0)
        let holderDone = DispatchSemaphore(value: 0)
        let firstBlocked = AtomicBool(false)
        let client = SatelliteClient(sendQueueCapacity: 4) { _, _, _, _, _, _ in
            if !firstBlocked.getAndSet(true) {
                entered.signal()
                _ = hold.wait(timeout: .now() + 2)
            }
            return 0
        }
        defer {
            hold.signal()
            client.closeSocket()
        }
        XCTAssertTrue(client.setConnectionParams(
            host: "127.0.0.1",
            udpPort: 9,
            token: DataPlaneTestHelpers.testToken,
            sessionKey: DataPlaneTestHelpers.testKey
        ))
        // Hold the turn on a helper thread so the calling thread tests non-blocking overflow.
        Thread {
            client.sendReport(controllerIndex: 0, report: GamepadReport())
            holderDone.signal()
        }.start()
        XCTAssertEqual(entered.wait(timeout: .now() + 2), .success, "holder thread entered sendto")
        let counts = enqueueBurst(client: client, count: 32)
        XCTAssertGreaterThan(counts.dropped, 0, "overflow must drop immediately without spinning or blocking")
        XCTAssertLessThanOrEqual(counts.accepted, 4)
        hold.signal()
        XCTAssertEqual(holderDone.wait(timeout: .now() + 2), .success)
        client.flushSends()
    }

    /// X-20: heartbeat ping timestamp and missed-ack count are stamped BEFORE
    /// sending the ping datagram so an instant loopback/LAN ack pairs cleanly.
    func testHeartbeatStampsLatencyAndMissCountBeforeSendingDatagram() {
        let ackDelivered = DispatchSemaphore(value: 0)
        let clientBox = TestLockedBox<SatelliteClient?>(nil)
        let client = SatelliteClient { _, _, count, _, _, _ in
            if let live = clientBox.get() {
                live.processIncoming(DataPlaneTestHelpers.ackDatagram(counter: 1))
                ackDelivered.signal()
            }
            return count
        }
        clientBox.set(client)
        defer {
            clientBox.set(nil)
            client.closeSocket()
        }
        XCTAssertTrue(client.setConnectionParams(
            host: "127.0.0.1",
            udpPort: 9,
            token: DataPlaneTestHelpers.testToken,
            sessionKey: DataPlaneTestHelpers.testKey
        ))
        client.heartbeatRunning.set(true)
        client.heartbeatTick()
        XCTAssertEqual(ackDelivered.wait(timeout: .now() + 2), .success, "deferred heartbeat must be sent")
        client.flushSends()
        XCTAssertEqual(client.latencySnapshot().samples, 1, "ping clock must be armed before the ping leaves")
        XCTAssertEqual(client.missedAcks.get(), 0, "missedAcks must be incremented before sending so the instant ack resets it to 0")
    }

    private func enqueueBurst(client: SatelliteClient, count: Int) -> (accepted: Int, dropped: Int) {
        var accepted = 0
        var dropped = 0
        let session = client.sender.currentSession
        for frame in 1 ... count {
            let ok = client.sender.send(
                session: session,
                msgType: ProtocolConstants.msgInput,
                payloadCount: ProtocolConstants.inputPayloadBytes
            ) { out in
                Encoders.writeInputPayload(
                    controllerIndex: 0,
                    report: GamepadReport(rx: Int16(frame)),
                    settledVersion: 1,
                    into: out
                )
            }
            if ok {
                accepted += 1
            } else {
                dropped += 1
            }
        }
        return (accepted, dropped)
    }

    private func sendConcurrently(_ client: SatelliteClient) {
        let group = DispatchGroup()
        for sender in 0 ..< Self.senders {
            group.enter()
            Thread {
                for frame in 0 ..< Self.sendsEach {
                    client.sendReport(controllerIndex: sender, report: GamepadReport(rx: Int16(frame)))
                }
                group.leave()
            }.start()
        }
        XCTAssertEqual(group.wait(timeout: .now() + 30), .success)
    }

    /// A loopback socket with room for the whole burst, so the kernel keeps
    /// what the senders send.
    private func bigLoopbackSocket() throws -> (fd: Int32, port: UInt16) {
        let (fd, port) = try XCTUnwrap(DataPlaneTestHelpers.bindLoopbackSocket())
        var bytes: Int32 = 8 << 20
        _ = setsockopt(fd, SOL_SOCKET, SO_RCVBUF, &bytes, socklen_t(MemoryLayout<Int32>.size))
        var timeout = timeval(tv_sec: 0, tv_usec: 200_000)
        _ = setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        return (fd, port)
    }

    /// Every datagram waiting, in arrival order.
    private func drain(_ fd: Int32) -> [Data] {
        var datagrams: [Data] = []
        while let datagram = DataPlaneTestHelpers.receiveDatagram(fd: fd) {
            datagrams.append(datagram)
        }
        return datagrams
    }
}
