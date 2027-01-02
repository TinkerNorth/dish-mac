// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import XCTest
@testable import DishCore
@testable import DishEngine

/// The control stream over a fake transport with the test playing the host:
/// the handshake, every send sealed and framed, the replug's order, the
/// keepalive, the host's events opened and dispatched, forged packets
/// dropped, and the two ways the link ends.
final class MoonlightControlSessionTests: XCTestCase, PlaysMoonlightHost {

    let rikey = hex("edf04a215c4fbea20934120c8480d855")
    private let clock = AtomicInt(100_000)
    private var transport: FakeControlTransport!
    private let events = TestLockedBox<[MoonlightEvent]>([])
    private let closedCount = TestLockedBox(0)
    private var session: MoonlightControlSession!

    override func setUp() {
        super.setUp()
        transport = FakeControlTransport()
        let clock = clock
        let events = events
        let closedCount = closedCount
        session = MoonlightControlSession(
            rikey: rikey,
            connectData: 0xFE88_1C39,
            transport: transport,
            now: { Int64(clock.get()) },
            random: { 7 },
            onEvent: { event in events.mutate { $0.append(event) } },
            onClosed: { closedCount.mutate { $0 += 1 } }
        )
    }

    override func tearDown() {
        session?.stop(sendTermination: false)
        session = nil
        super.tearDown()
    }

    private func connect() async -> Bool {
        guard let active = session else { return false }
        let handshake = Task { await active.connect() }
        try? await Task.sleep(nanoseconds: 50_000_000)
        transport.deliver(verifyConnect())
        return await handshake.value
    }

    // MARK: - Tests

    func testTheHandshakeConnectsOnVerifyConnect() async {
        XCTAssertEqual(session.state, .idle)
        let connected = await connect()
        XCTAssertTrue(connected)
        XCTAssertEqual(session.state, .connected)
        let sent = transport.takeSent()
        XCTAssertEqual(sent.first.map { Array($0.prefix(2)) }, [0x8F, 0xFF], "CONNECT to no peer yet")
        XCTAssertEqual(sent.first?.count, 4 + 48)
    }

    func testAHostThatNeverAnswersFailsTheHandshakeAtTheDeadline() async throws {
        clock.set(0)
        let active = try XCTUnwrap(session)
        let handshake = Task { await active.connect() }
        try? await Task.sleep(nanoseconds: 150_000_000)
        clock.set(Int(MoonlightControlSession.handshakeTimeoutMs + 1))
        let connected = await handshake.value
        XCTAssertFalse(connected)
        XCTAssertEqual(session.state, .closed)
        XCTAssertGreaterThanOrEqual(transport.takeSent().count, 1, "at least the CONNECT went out")
    }

    func testSendsAreSealedWithOneCounterAndFramedForChannelZero() async throws {
        _ = await connect()
        _ = transport.takeSent()
        session.sendControllerArrival(MoonlightInput.PadArrival(controller: 0, type: 2, capabilities: 0xFF, supportedButtons: 0x0010_F7FF))
        session.sendControllerState(MoonlightInput.PadFrame(controller: 0, activeMask: 1, buttons: MoonlightButton.buttonA))
        session.sendControllerBattery(controller: 0, state: MoonlightBatteryState.charging, percentage: 88)
        session.flushEnetForTesting()
        let cmds = reliableCommands(in: transport.takeSent())
        XCTAssertEqual(cmds.count, 3)
        XCTAssertEqual(cmds.map(\.commandByte), [0x86, 0x86, 0x86], "reliable, wants ACK")
        XCTAssertEqual(cmds.map(\.channel), [0, 0, 0], "channel 0")
        XCTAssertEqual(cmds.map(\.reliableSequence), [1, 2, 3], "counted from 1")
        XCTAssertEqual(cmds.map(\.packetType), [0x0001, 0x0001, 0x0001], "every payload is an encrypted control packet")
        XCTAssertEqual(cmds.map(\.controlSeq), [0, 1, 2], "one monotonic sequence for the whole stream")
        XCTAssertEqual(
            try XCTUnwrap(cmds[0].plaintext),
            MoonlightInput.controllerArrival(.init(controller: 0, type: 2, capabilities: 0xFF, supportedButtons: 0x0010_F7FF))
        )
        XCTAssertEqual(try XCTUnwrap(cmds[2].plaintext), MoonlightInput.controllerBattery(controller: 0, state: 3, percentage: 88))
    }

    func testAReplugIsTheUnplugThenTheArrivalUnderOneHold() async throws {
        _ = await connect()
        _ = transport.takeSent()
        let arrival = MoonlightInput.PadArrival(controller: 1, type: 1, capabilities: 0x47, supportedButtons: 0xF7FF)
        session.sendControllerReplug(number: 1, otherPadsMask: 0b0101, arrival: arrival)
        session.flushEnetForTesting()
        let sent = transport.takeSent()
        XCTAssertEqual(sent.count, 1, "atomic Replug pair coalesces into one UDP datagram")
        let cmds = reliableCommands(in: sent)
        XCTAssertEqual(cmds.count, 2)
        XCTAssertEqual(cmds.map(\.reliableSequence), [1, 2])
        XCTAssertEqual(cmds.map(\.controlSeq), [0, 1])
        XCTAssertEqual(
            try XCTUnwrap(cmds[0].plaintext),
            MoonlightInput.controllerMulti(.init(controller: 1, activeMask: 0b0101)),
            "pad 1 named with its bit cleared"
        )
        XCTAssertEqual(try XCTUnwrap(cmds[1].plaintext), MoonlightInput.controllerArrival(arrival))
    }

    func testNothingIsSentOrSpentBeforeTheLinkIsUp() {
        session.sendControllerState(MoonlightInput.PadFrame(controller: 0, activeMask: 1))
        session.sendMouseMoveRel(deltaX: 1, deltaY: 1)
        XCTAssertEqual(transport.takeSent(), [], "dropped, not framed into the void")
    }

    func testTheKeepaliveGoesOutEveryHalfSecondOfTheClock() async {
        _ = await connect()
        _ = transport.takeSent()
        session.tick()
        session.flushEnetForTesting()
        XCTAssertEqual(transport.takeSent(), [], "just connected")
        clock.set(clock.get() + 500)
        session.tick()
        session.flushEnetForTesting()
        let pings = transport.takeSent().compactMap(plaintext(of:))
        XCTAssertEqual(pings, [MoonlightInput.periodicPing()])
        clock.set(clock.get() + 499)
        session.tick()
        session.flushEnetForTesting()
        XCTAssertEqual(transport.takeSent().compactMap(plaintext(of:)), [])
    }

    func testTheHostsEventsAreOpenedAndDispatchedAndForgeriesDropped() async {
        _ = await connect()
        _ = transport.takeSent()
        transport.deliver(hostPacket(seq: 1, plaintext: hex("0b010a00000000000100341200ff"), hostSeq: 0))
        transport.deliver(hostPacket(seq: 2, plaintext: hex("025505000000102030"), hostSeq: 1))
        var forged = hostPacket(seq: 3, plaintext: hex("0901040080030023"), hostSeq: 2)
        forged[forged.count - 1] ^= 0xFF
        transport.deliver(forged)
        session.flushEnetForTesting()
        session.flushEventsForTesting()
        let seen: [MoonlightEvent] = events.get()
        XCTAssertEqual(
            seen,
            [.rumble(controller: 1, low: 0x1234, high: 0xFF00), .rgbLed(controller: 0, red: 0x10, green: 0x20, blue: 0x30)]
        )
        XCTAssertEqual(transport.takeSent().count, 3, "each host command acknowledged, the forged one included")
    }

    func testStopSendsTerminationThenDisconnectThenClosesTheSocket() async throws {
        _ = await connect()
        _ = transport.takeSent()
        session.stop()
        let sent = transport.takeSent()
        XCTAssertEqual(sent.count, 2)
        XCTAssertEqual(try XCTUnwrap(plaintext(of: sent[0])), MoonlightInput.termination())
        XCTAssertEqual(Array(sent[1][4 ..< 6]), [0x44, 0xFF], "the unsequenced DISCONNECT")
        XCTAssertTrue(transport.closed)
        XCTAssertEqual(session.state, .closed)
        session.sendControllerState(MoonlightInput.PadFrame(controller: 0, activeMask: 1))
        XCTAssertEqual(transport.takeSent(), [])
    }

    func testAPeerThatStopsAcknowledgingClosesTheLinkAndSaysSo() async {
        _ = await connect()
        session.sendControllerState(MoonlightInput.PadFrame(controller: 0, activeMask: 1))
        session.flushEnetForTesting()
        for _ in 0 ..< 40 where session.state == .connected {
            clock.set(clock.get() + 6000)
            session.tick()
            session.flushEnetForTesting()
        }
        session.flushEventsForTesting()
        XCTAssertEqual(session.state, .closed)
        XCTAssertEqual(closedCount.get(), 1)
        XCTAssertTrue(session.linkReport.hasPrefix("peer stopped acknowledging"))
    }
}

/// Hex to bytes, for the vectors; the core's own helper lives in another test target.
private func hex(_ text: String) -> Data {
    var out = Data()
    var index = text.startIndex
    while index < text.endIndex {
        let next = text.index(index, offsetBy: 2)
        out.append(UInt8(text[index ..< next], radix: 16) ?? 0)
        index = next
    }
    return out
}
