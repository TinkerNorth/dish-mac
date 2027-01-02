// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import XCTest
@testable import DishCore
@testable import DishEngine

/// `TurnQueue` direct-send serialization guarantees on `MoonlightControlSession`:
/// inbound AES-GCM decryption runs strictly outside `taken`, contended producers
/// return wait-free while the holder coalesces their reports into one UDP flush,
/// host events stay ordered under concurrent outbound traffic, and multi-thread
/// senders preserve strict 1-to-1 `(enetReliableSequence, controlSeq)` pairing.
final class MoonlightControlSessionLockTests: XCTestCase, PlaysMoonlightHost {
    let rikey = Data((0 ..< 16).map { UInt8($0 * 7 + 3) })
    private let clock = AtomicInt(100_000)
    private let transport = FakeControlTransport()
    private let events = TestLockedBox<[MoonlightEvent]>([])

    func testAReportSentWhileTheHostsPacketIsOpeningWaitsOnlyForTheBookkeeping() {
        let decrypt = Hold()
        let aes = MoonlightControlCipher.aesGcm(rikey: rikey)
        let session = makeSession(MoonlightControlCipher(sealInto: aes.sealInto) { packet in
            decrypt.pass()
            return aes.open(packet)
        })
        defer { session.stop(sendTermination: false) }
        XCTAssertTrue(connect(session))
        XCTAssertFalse(transport.takeSent().isEmpty, "the CONNECT went out")
        let transport = transport
        let packet = hostPacket(seq: 1, plaintext: rumble(controller: 1, low: 0x1234, high: 0xFF00), hostSeq: 0)
        let delivery = DispatchQueue(label: "test.moonlight.transport")
        delivery.async { transport.deliver(packet) }
        XCTAssertEqual(decrypt.entered.wait(timeout: .now() + 2), .success, "the receive path is opening the host's packet")
        let sent = DispatchSemaphore(value: 0)
        DispatchQueue.global().async {
            session.sendControllerState(MoonlightInput.PadFrame(controller: 0, activeMask: 1, rightX: 7))
            sent.signal()
        }
        XCTAssertEqual(sent.wait(timeout: .now() + 2), .success, "the direct report did not wait for the decrypt")
        let midway = transport.takeSent()
        XCTAssertEqual(midway.count, 2, "the host's packet acknowledged before it was opened, then the direct report")
        XCTAssertEqual(midway.last.flatMap(plaintext(of:)), MoonlightInput.controllerMulti(.init(controller: 0, activeMask: 1, rightX: 7)))
        XCTAssertEqual(events.get(), [], "the event waits for its open")
        decrypt.release()
        delivery.sync {}
        session.flushEventsForTesting()
        XCTAssertEqual(events.get(), [.rumble(controller: 1, low: 0x1234, high: 0xFF00)])
    }

    func testContendedProducerReturnsWaitFreeAndHolderCoalescesIntoOneDatagram() {
        let sealing = Hold()
        let armed = AtomicBool(false)
        let aes = MoonlightControlCipher.aesGcm(rikey: rikey)
        let session = makeSession(MoonlightControlCipher(sealInto: { seq, plaintext, output in
            if armed.get() {
                sealing.pass()
            }
            return aes.sealInto(seq, plaintext, output)
        }, open: aes.open))
        defer { session.stop(sendTermination: false) }
        XCTAssertTrue(connect(session))
        _ = transport.takeSent()

        armed.set(true)
        let firstDone = DispatchSemaphore(value: 0)
        DispatchQueue.global().async {
            session.sendControllerState(MoonlightInput.PadFrame(controller: 0, activeMask: 1, rightX: 9))
            firstDone.signal()
        }
        XCTAssertEqual(sealing.entered.wait(timeout: .now() + 2), .success, "first thread holds the turn inside seal")

        // Second producer must return immediately without waiting for the holder.
        let secondDone = DispatchSemaphore(value: 0)
        DispatchQueue.global().async {
            session.sendControllerState(MoonlightInput.PadFrame(controller: 0, activeMask: 1, rightX: 10))
            secondDone.signal()
        }
        XCTAssertEqual(secondDone.wait(timeout: .now() + 2), .success, "contended producer returned wait-free")
        XCTAssertEqual(transport.takeSent(), [], "nothing flushed until holder finishes its turn")

        sealing.release()
        XCTAssertEqual(firstDone.wait(timeout: .now() + 2), .success)
        let datagrams = transport.takeSent()
        XCTAssertEqual(datagrams.count, 1, "holder drained second item and coalesced both into one UDP flush")
        let cmds = reliableCommands(in: datagrams)
        XCTAssertEqual(cmds.count, 2)
        XCTAssertEqual(cmds.map(\.reliableSequence), [1, 2])
        XCTAssertEqual(cmds.map(\.controlSeq), [0, 1])
        XCTAssertEqual(cmds.compactMap(\.plaintext), [
            MoonlightInput.controllerMulti(.init(controller: 0, activeMask: 1, rightX: 9)),
            MoonlightInput.controllerMulti(.init(controller: 0, activeMask: 1, rightX: 10))
        ])
    }

    func testTheHostsEventsComeOutInTheOrderTheyCameWhileReportsGoOut() {
        let session = makeSession(.aesGcm(rikey: rikey))
        defer { session.stop(sendTermination: false) }
        XCTAssertTrue(connect(session))
        let transport = transport
        let lows = (1 ... 40).map { UInt16($0) }
        let packets = lows.enumerated().map { index, low in
            hostPacket(seq: UInt16(index + 1), plaintext: rumble(controller: 0, low: low, high: 0), hostSeq: UInt32(index))
        }
        let reports = DispatchGroup()
        DispatchQueue.global().async(group: reports) {
            for frame in 0 ..< 200 {
                session.sendControllerState(MoonlightInput.PadFrame(controller: 0, activeMask: 1, rightX: Int16(frame)))
            }
        }
        let delivery = DispatchQueue(label: "test.moonlight.transport")
        for packet in packets {
            delivery.async { transport.deliver(packet) }
        }
        delivery.sync {}
        XCTAssertEqual(reports.wait(timeout: .now() + 5), .success)
        session.flushEnetForTesting()
        session.flushEventsForTesting()
        XCTAssertEqual(events.get(), lows.map { MoonlightEvent.rumble(controller: 0, low: $0, high: 0) })
    }

    func testSendersOnManyThreadsPreserveStrictOneToOneEnetAndControlSequenceOrder() {
        let session = makeSession(.aesGcm(rikey: rikey))
        defer { session.stop(sendTermination: false) }
        XCTAssertTrue(connect(session))
        XCTAssertFalse(transport.takeSent().isEmpty, "the CONNECT went out")
        let threads = 4
        let each = 50
        DispatchQueue.concurrentPerform(iterations: threads) { thread in
            for frame in 0 ..< each {
                session.sendControllerState(MoonlightInput.PadFrame(controller: UInt8(thread), activeMask: 0xF, rightX: Int16(frame)))
            }
        }
        session.flushEnetForTesting()
        let cmds = reliableCommands(in: transport.takeSent())
        XCTAssertEqual(cmds.count, threads * each)
        XCTAssertEqual(cmds.map(\.reliableSequence), Array(1 ... UInt16(threads * each)), "strict monotonic ENet sequence")
        XCTAssertEqual(cmds.map(\.controlSeq), Array(0 ..< UInt32(threads * each)), "strict monotonic 1-to-1 control sequence")
        XCTAssertEqual(cmds.compactMap(\.plaintext).count, cmds.count, "every packet opens under the sequence it carries")
        XCTAssertEqual(session.reliableSlabFallbackCount, 0, "zero ENet slab fallbacks under 200 concurrent sends")
    }

    // MARK: - Fixtures

    private func makeSession(_ cipher: MoonlightControlCipher) -> MoonlightControlSession {
        let clock = clock
        let events = events
        return MoonlightControlSession(
            cipher: cipher,
            connectData: 0xFE88_1C39,
            transport: transport,
            now: { Int64(clock.get()) },
            random: { 7 },
            onEvent: { event in events.mutate { $0.append(event) } },
            onClosed: {},
            hooks: MoonlightControlHooks(terminationAckTimeoutMs: 0)
        )
    }

    private func connect(_ session: MoonlightControlSession) -> Bool {
        let connected = AtomicBool(false)
        let settled = DispatchSemaphore(value: 0)
        Task {
            let ok = await session.connect()
            connected.set(ok)
            settled.signal()
        }
        Thread.sleep(forTimeInterval: 0.05)
        transport.deliver(verifyConnect())
        guard settled.wait(timeout: .now() + 5) == .success else { return false }
        return connected.get()
    }
}

private final class Hold: Sendable {
    let entered = DispatchSemaphore(value: 0)
    private let released = DispatchSemaphore(value: 0)
    private let first = AtomicBool(true)

    func pass() {
        guard first.getAndSet(false) else { return }
        entered.signal()
        released.wait()
    }

    func release() {
        released.signal()
    }
}

private func rumble(controller: UInt16, low: UInt16, high: UInt16) -> Data {
    var writer = ByteWriter(capacity: 14)
    writer.u16LE(MoonlightProtocol.eventRumbleData)
    writer.u16LE(10)
    writer.u32LE(0)
    writer.u16LE(controller)
    writer.u16LE(low)
    writer.u16LE(high)
    return writer.data
}
