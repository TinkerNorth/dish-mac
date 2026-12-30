// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import CryptoKit
import DishCore
import XCTest
@testable import DishEngine

/// Session-state behavior of the protocol-1 data-plane client, driven
/// deterministically through `processIncoming` + a loopback capture socket:
/// the enriched-ack snapshot (gap G9 parse side), close-notify (G10 parse
/// side), the heartbeat-RTT latency window (G13), the send-counter exposure
/// for the proactive re-key poll (G4), and the full per-session state reset a
/// re-key performs (G1/G2). The live timer/receive-loop flows ride the
/// FakeSatellite-driven manager tests instead.
final class SatelliteClientDataPlaneTests: XCTestCase {

    // MARK: - Enriched heartbeat ack (gap G9 parse side)

    func testAckSnapshotNilBeforeFirstAck() throws {
        let client = try XCTUnwrap(DataPlaneTestHelpers.makeClient())
        defer { client.closeSocket() }
        XCTAssertNil(client.heartbeatAckSnapshot())
    }

    func testAckSnapshotReflectsParsedEnrichedFields() throws {
        let client = try XCTUnwrap(DataPlaneTestHelpers.makeClient())
        defer { client.closeSocket() }
        client.processIncoming(DataPlaneTestHelpers.ackDatagram(counter: 1, backend: false, count: 2, epoch: 77, bitmap: 0b101))
        let snapshot = try XCTUnwrap(client.heartbeatAckSnapshot())
        XCTAssertFalse(snapshot.backendAvailable)
        XCTAssertEqual(snapshot.activeCount, 2)
        XCTAssertEqual(snapshot.epoch, 77)
        XCTAssertEqual(snapshot.bitmap, 0b101)
    }

    func testAckResetsMissCounterAndRevivesLiveness() throws {
        let client = try XCTUnwrap(DataPlaneTestHelpers.makeClient())
        defer { client.closeSocket() }
        client.missedAcks.set(4)
        client.connectionAlive.set(false)
        client.processIncoming(DataPlaneTestHelpers.ackDatagram(counter: 1))
        XCTAssertEqual(client.missedAcks.get(), 0)
        XCTAssertTrue(client.connectionAlive.get())
    }

    func testShortAckCountsForLivenessButNotReconcile() throws {
        // A bare (pre-protocol-1) ack still proves the path; the reconcile
        // snapshot stays empty rather than guessing epoch/bitmap.
        let client = try XCTUnwrap(DataPlaneTestHelpers.makeClient())
        defer { client.closeSocket() }
        client.missedAcks.set(3)
        client.processIncoming(DataPlaneTestHelpers.sealDownlink(
            msgType: ProtocolConstants.msgHeartbeatAck,
            payload: Data([1, 0]),
            counter: 1
        ))
        XCTAssertEqual(client.missedAcks.get(), 0)
        XCTAssertTrue(client.connectionAlive.get())
        XCTAssertNil(client.heartbeatAckSnapshot())
    }

    // MARK: - Close notify (gap G10 parse side)

    func testCloseNotifyLatchesReasonMarksDeadAndFiresCallback() throws {
        let client = try XCTUnwrap(DataPlaneTestHelpers.makeClient())
        defer { client.closeSocket() }
        let received = TestLockedBox<[CloseReason]>([])
        client.onSessionClose = { reason in received.mutate { $0.append(reason) } }

        client.processIncoming(DataPlaneTestHelpers.sealDownlink(
            msgType: ProtocolConstants.msgSessionClose,
            payload: Data([CloseReason.kicked.rawValue]),
            counter: 1
        ))

        XCTAssertEqual(received.get(), [.kicked])
        XCTAssertEqual(client.sessionCloseReason.get(), Int(CloseReason.kicked.rawValue))
        XCTAssertFalse(client.connectionAlive.get(), "close marks dead NOW — no death-window wait")
    }

    func testCloseNotifyUnpairedReasonRoundTrips() throws {
        let client = try XCTUnwrap(DataPlaneTestHelpers.makeClient())
        defer { client.closeSocket() }
        let received = TestLockedBox<CloseReason?>(nil)
        client.onSessionClose = { received.set($0) }
        client.processIncoming(DataPlaneTestHelpers.sealDownlink(
            msgType: ProtocolConstants.msgSessionClose,
            payload: Data([CloseReason.unpaired.rawValue]),
            counter: 1
        ))
        XCTAssertEqual(received.get(), .unpaired)
        XCTAssertEqual(closeActionForReason(.unpaired), .dropKeyAndStale, "W3-A policy input stays intact")
    }

    func testUnknownFutureCloseReasonDegradesToShutdown() throws {
        // Like the C++ ports' default arm: an unknown byte is a transient
        // close (backoff-retry), surfaced as .shutdown.
        let client = try XCTUnwrap(DataPlaneTestHelpers.makeClient())
        defer { client.closeSocket() }
        let received = TestLockedBox<CloseReason?>(nil)
        client.onSessionClose = { received.set($0) }
        client.processIncoming(DataPlaneTestHelpers.sealDownlink(
            msgType: ProtocolConstants.msgSessionClose,
            payload: Data([0x7F]),
            counter: 1
        ))
        XCTAssertEqual(received.get(), .shutdown)
        XCTAssertEqual(client.sessionCloseReason.get(), 0x7F, "the latch keeps the RAW byte")
        XCTAssertFalse(client.connectionAlive.get())
    }

    func testEmptyClosePayloadIsDropped() throws {
        let client = try XCTUnwrap(DataPlaneTestHelpers.makeClient())
        defer { client.closeSocket() }
        let fired = AtomicBool(false)
        client.onSessionClose = { _ in fired.set(true) }
        client.processIncoming(DataPlaneTestHelpers.sealDownlink(
            msgType: ProtocolConstants.msgSessionClose,
            payload: Data(),
            counter: 1
        ))
        XCTAssertFalse(fired.get())
        XCTAssertEqual(client.sessionCloseReason.get(), -1)
        XCTAssertTrue(client.connectionAlive.get())
    }

    // MARK: - Latency window (gap G13)

    func testLatencySnapshotSeedsFromPairedAck() throws {
        let client = try XCTUnwrap(DataPlaneTestHelpers.makeClient())
        defer { client.closeSocket() }
        XCTAssertNil(client.latencySnapshot().p50OneWayMs)
        XCTAssertEqual(client.latencySnapshot().samples, 0)

        client.armLatencyPing(nowMs: SatelliteClient.monotonicNowMs())
        client.processIncoming(DataPlaneTestHelpers.ackDatagram(counter: 1))

        let snapshot = client.latencySnapshot()
        XCTAssertEqual(snapshot.samples, 1)
        let p50 = try XCTUnwrap(snapshot.p50OneWayMs)
        XCTAssertGreaterThanOrEqual(p50, 0)
        XCTAssertLessThan(p50, 2500, "a loopback-instant RTT must sit far under the 5 s loss cap")
    }

    func testDuplicateAckDoesNotDoubleCountTheInFlightPing() throws {
        let client = try XCTUnwrap(DataPlaneTestHelpers.makeClient())
        defer { client.closeSocket() }
        client.armLatencyPing(nowMs: SatelliteClient.monotonicNowMs())
        client.processIncoming(DataPlaneTestHelpers.ackDatagram(counter: 1))
        client.processIncoming(DataPlaneTestHelpers.ackDatagram(counter: 2))
        XCTAssertEqual(client.latencySnapshot().samples, 1, "the ping clock is consumed once")
    }

    // MARK: - Send counter exposure + re-key reset (gaps G4, G1/G2)

    func testSendCounterTracksUplinkSends() throws {
        let (fd, port) = try XCTUnwrap(DataPlaneTestHelpers.bindLoopbackSocket())
        defer { close(fd) }
        let client = try XCTUnwrap(DataPlaneTestHelpers.makeClient(port: port))
        defer { client.closeSocket() }
        XCTAssertEqual(client.sendCounter, 0)
        client.sendReport(controllerIndex: 0, report: GamepadReport(buttons: 0, lt: 0, rt: 0, lx: 0, ly: 0, rx: 0, ry: 0))
        client.sendBattery(controllerIndex: 0, level: 50, status: .charging)
        client.flushSends()
        XCTAssertEqual(client.sendCounter, 2)
        XCTAssertFalse(counterNeedsRepush(client.sendCounter))
        client.placeSendCounter(UInt64(ProtocolConstants.counterRepushThreshold))
        XCTAssertTrue(counterNeedsRepush(client.sendCounter), "the G4 poll sees the exposed counter")
    }

    func testExhaustedCounterGoesSilentInsteadOfWrapping() throws {
        // Contract §Crypto: a counter can never wrap — nonce reuse under one
        // key would be catastrophic. Past 2^32 − 1 the client stops sending
        // (the session self-heals via re-PUT; G4 re-keys long before).
        let (fd, port) = try XCTUnwrap(DataPlaneTestHelpers.bindLoopbackSocket())
        defer { close(fd) }
        let client = try XCTUnwrap(DataPlaneTestHelpers.makeClient(port: port))
        defer { client.closeSocket() }

        client.placeSendCounter(UInt64(UInt32.max) - 1)
        client.sendBattery(controllerIndex: 0, level: 1, status: .unknown)
        let last = try XCTUnwrap(DataPlaneTestHelpers.receiveDatagram(fd: fd))
        XCTAssertEqual(
            DataPlaneTestHelpers.openUplink(last)?.counter,
            UInt32.max,
            "the final counter value is still usable"
        )

        client.sendBattery(controllerIndex: 0, level: 2, status: .unknown)
        client.sendBattery(controllerIndex: 0, level: 3, status: .unknown)
        client.flushSends()
        XCTAssertNil(
            DataPlaneTestHelpers.receiveDatagram(fd: fd),
            "past exhaustion the session goes silent — no wrapped nonces on the wire"
        )
        XCTAssertEqual(client.sendCounter, UInt32.max, "the G4 poll keeps reading re-PUT needed")
        XCTAssertTrue(counterNeedsRepush(client.sendCounter))
    }

    func testEndpointSwapJoinsTheReceiveLoopBeforeClosingItsSocket() throws {
        // The class invariant ("receive loop joined before the fd closes")
        // must hold on the live endpoint-swap replace path too, not just
        // `closeSocket` — otherwise a blocked recv can land on a reused fd.
        let (fdA, portA) = try XCTUnwrap(DataPlaneTestHelpers.bindLoopbackSocket())
        defer { close(fdA) }
        let (fdB, portB) = try XCTUnwrap(DataPlaneTestHelpers.bindLoopbackSocket())
        defer { close(fdB) }
        let client = try XCTUnwrap(DataPlaneTestHelpers.makeClient(port: portA))
        defer { client.closeSocket() }
        client.startReceiveLoop()
        XCTAssertTrue(client.ackRunning.get())

        XCTAssertTrue(client.setConnectionParams(
            host: "127.0.0.1",
            udpPort: portB,
            token: DataPlaneTestHelpers.testToken,
            sessionKey: DataPlaneTestHelpers.testKey
        ))

        XCTAssertFalse(
            client.ackRunning.get(),
            "an endpoint swap must stop the receive loop before the old fd closes"
        )
        XCTAssertEqual(
            client.receiveDrained.wait(timeout: .now()),
            .success,
            "the old receive loop must have exited (joined), not been left on a closed fd"
        )
        XCTAssertTrue(client.isOpen)
        client.sendBattery(controllerIndex: 0, level: 9, status: .unknown)
        XCTAssertNotNil(
            DataPlaneTestHelpers.receiveDatagram(fd: fdB),
            "the client must be aimed at the NEW endpoint after the swap"
        )
    }

    // MARK: - Version-2 return paths and the settled frame shape

    func testTriggerEffectsAndPlayerLedsDispatchToTheirCallbacks() throws {
        let client = try XCTUnwrap(DataPlaneTestHelpers.makeClient())
        defer { client.closeSocket() }
        let effects = TestLockedBox<[TriggerEffectsCommand]>([])
        let leds = TestLockedBox<[PlayerLedsCommand]>([])
        client.onTriggerEffects = { command in effects.mutate { $0.append(command) } }
        client.onPlayerLeds = { command in leds.mutate { $0.append(command) } }
        let left = [UInt8](repeating: 0x21, count: 11)
        let right = [UInt8](repeating: 0x25, count: 11)
        client.processIncoming(DataPlaneTestHelpers.sealDownlink(
            msgType: ProtocolConstants.msgTriggerEffects,
            payload: Data([3] + left + right),
            counter: 1
        ))
        client.processIncoming(DataPlaneTestHelpers.sealDownlink(
            msgType: ProtocolConstants.msgPlayerLeds,
            payload: Data([3, 0b10101]),
            counter: 2
        ))
        XCTAssertEqual(effects.get(), [TriggerEffectsCommand(controllerIndex: 3, left: left, right: right)])
        XCTAssertEqual(leds.get(), [PlayerLedsCommand(controllerIndex: 3, ledMask: 0b10101)])
    }

    func testATruncatedFeedbackFrameIsDroppedSilently() throws {
        let client = try XCTUnwrap(DataPlaneTestHelpers.makeClient())
        defer { client.closeSocket() }
        let fired = AtomicInt(0)
        client.onTriggerEffects = { _ in _ = fired.incrementAndGet() }
        client.onPlayerLeds = { _ in _ = fired.incrementAndGet() }
        client.processIncoming(DataPlaneTestHelpers.sealDownlink(
            msgType: ProtocolConstants.msgTriggerEffects,
            payload: Data([3, 1, 2]),
            counter: 1
        ))
        client.processIncoming(DataPlaneTestHelpers.sealDownlink(msgType: ProtocolConstants.msgPlayerLeds, payload: Data([3]), counter: 2))
        XCTAssertEqual(fired.get(), 0)
    }

    func testTheTouchpadFrameShapeFollowsTheSettledVersion() throws {
        let (fd, port) = try XCTUnwrap(DataPlaneTestHelpers.bindLoopbackSocket())
        defer { close(fd) }
        let client = try XCTUnwrap(DataPlaneTestHelpers.makeClient(port: port))
        defer { client.closeSocket() }
        let sample = TouchpadSample(finger0: .none, finger1: .none, buttonPressed: true)

        client.sendTouchpad(controllerIndex: 0, sample: sample, eventTimeMs: 1)
        let versionOne = try XCTUnwrap(DataPlaneTestHelpers.receiveDatagram(fd: fd))
        XCTAssertEqual(
            DataPlaneTestHelpers.openUplink(versionOne)?.inner.payload.count,
            16,
            "a session settled on 1 streams the 16-byte frame"
        )

        XCTAssertTrue(client.setConnectionParams(
            host: "127.0.0.1",
            udpPort: port,
            token: DataPlaneTestHelpers.testToken,
            sessionKey: DataPlaneTestHelpers.testKey,
            protocolVersion: 3
        ))
        client.sendTouchpad(controllerIndex: 0, sample: sample, eventTimeMs: 1)
        let versionThree = try XCTUnwrap(DataPlaneTestHelpers.receiveDatagram(fd: fd))
        let inner = try XCTUnwrap(DataPlaneTestHelpers.openUplink(versionThree)?.inner)
        XCTAssertEqual(inner.payload.count, 19, "a session settled on 3 streams the POINTER frame")
        XCTAssertEqual([UInt8](inner.payload)[2], ProtocolConstants.pointerButtonLeft)
    }

    func testTheInputFrameShapeFollowsTheSettledVersion() throws {
        let (fd, port) = try XCTUnwrap(DataPlaneTestHelpers.bindLoopbackSocket())
        defer { close(fd) }
        let client = try XCTUnwrap(DataPlaneTestHelpers.makeClient(port: port))
        defer { client.closeSocket() }
        let report = GamepadReport(buttons: 0x0001, extButtons: 0x0000_1003)

        client.sendReport(controllerIndex: 2, report: report)
        let versionOne = try XCTUnwrap(DataPlaneTestHelpers.receiveDatagram(fd: fd))
        XCTAssertEqual(
            DataPlaneTestHelpers.openUplink(versionOne)?.inner.payload.count,
            13,
            "a session settled on 1 streams the 13-byte frame whatever the word"
        )

        XCTAssertTrue(client.setConnectionParams(
            host: "127.0.0.1",
            udpPort: port,
            token: DataPlaneTestHelpers.testToken,
            sessionKey: DataPlaneTestHelpers.testKey,
            protocolVersion: 4
        ))
        client.sendReport(controllerIndex: 2, report: report)
        let versionFour = try XCTUnwrap(DataPlaneTestHelpers.receiveDatagram(fd: fd))
        let inner = try XCTUnwrap(DataPlaneTestHelpers.openUplink(versionFour)?.inner)
        XCTAssertEqual(inner.payload.count, 17, "a session settled on 4 carries the extended-buttons word")
        XCTAssertEqual([UInt8](inner.payload.suffix(4)), [0x03, 0x10, 0x00, 0x00])
    }

    func testClosedClientDropsSendsWithoutTrapping() throws {
        let client = try XCTUnwrap(DataPlaneTestHelpers.makeClient())
        client.closeSocket()
        client.sendReport(controllerIndex: 0, report: GamepadReport(buttons: 0, lt: 0, rt: 0, lx: 0, ly: 0, rx: 0, ry: 0))
        XCTAssertEqual(client.sendCounter, 0, "sends on a closed client are dropped before sealing")
    }

    /// The receive loop opens the rumble, light bar and audio the pads wait
    /// on, and the heartbeat keeps their session up: neither may queue behind
    /// work of a lower class than the input queue's.
    func testTheReceiveLoopAndTheHeartbeatRunAtTheInputQueuesQuality() {
        let client = SatelliteClient()
        XCTAssertEqual(client.ackQueue.qos, .userInteractive)
        XCTAssertEqual(client.heartbeatQueue.qos, .userInteractive)
    }
}
