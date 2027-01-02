// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import CryptoKit
import Darwin
import DishCore
import Foundation
import XCTest
@testable import DishEngine

/// Hot-path behavior of `SatelliteSender`: direct calling-thread send, wait-free
/// contention hand-off, `maxPerCall` bound + overflow thread wake, `sendDeferred`
/// priority-inversion bypass (`N3`), oversize latch reset (`N4`), refused sends,
/// zero idle wakeups, and multi-producer crossfire.
final class SatelliteSenderTests: XCTestCase {

    func testIdleSendExecutesDirectlyOnCallingThreadWithoutWakingSenderThread() {
        let sendCounter = AtomicWord.allocate(0)
        defer { sendCounter.deallocate() }
        let callerThread = ObjectIdentifier(Thread.current)
        let sendThreadMatched = AtomicBool(false)
        let sends = AtomicCounter()
        let sender = makeKeyedSender(sendCounter: sendCounter) { _, _, count, _, _, _ in
            if ObjectIdentifier(Thread.current) == callerThread {
                sendThreadMatched.set(true)
            }
            sends.increment()
            return count
        }
        defer { _ = sender.close() }

        let ok = sender.send(
            session: sender.currentSession,
            msgType: ProtocolConstants.msgInput,
            payloadCount: ProtocolConstants.inputPayloadBytes
        ) { out in out[0] = 1 }

        XCTAssertTrue(ok)
        XCTAssertEqual(sends.current(), 1, "datagram must already be handed to sendto before send() returns")
        XCTAssertTrue(sendThreadMatched.get(), "idle send must execute on the calling thread")
        XCTAssertEqual(sender.senderThreadWakeupCount, 0, "idle direct send must never wake the background sender thread")
    }

    func testContendedProducerReturnsWithoutWaitingAndHolderSendsBothInOrder() {
        let sendCounter = AtomicWord.allocate(0)
        defer { sendCounter.deallocate() }
        let entered = DispatchSemaphore(value: 0)
        let release = DispatchSemaphore(value: 0)
        let holderDone = DispatchSemaphore(value: 0)
        let firstCall = AtomicBool(false)
        let sentBytes = TestLockedBox<[Data]>([])
        let sender = makeKeyedSender(sendCounter: sendCounter) { _, bytes, count, _, _, _ in
            if let bytes, count > 0 {
                sentBytes.mutate { $0.append(Data(bytes: bytes, count: count)) }
            }
            if !firstCall.getAndSet(true) {
                entered.signal()
                _ = release.wait(timeout: .now() + 2)
            }
            return count
        }
        defer {
            release.signal()
            _ = sender.close()
        }
        let session = sender.currentSession
        Thread {
            _ = sender.send(session: session, msgType: ProtocolConstants.msgInput, payloadCount: 4) { $0[0] = 1 }
            holderDone.signal()
        }.start()
        XCTAssertEqual(entered.wait(timeout: .now() + 2), .success)

        let secondOk = sender.send(session: session, msgType: ProtocolConstants.msgInput, payloadCount: 4) { $0[0] = 2 }
        XCTAssertTrue(secondOk, "contended producer must enqueue and return without waiting")
        XCTAssertEqual(sentBytes.get().count, 1, "contended producer must not run sendto")

        release.signal()
        XCTAssertEqual(holderDone.wait(timeout: .now() + 2), .success)
        let captured = sentBytes.get()
        XCTAssertEqual(captured.count, 2)
        XCTAssertEqual(captured.compactMap { DataPlaneTestHelpers.openUplink($0)?.counter }, [1, 2])
        XCTAssertEqual(sender.senderThreadWakeupCount, 0)
    }

    func testPastMaxPerCallBoundTheBackgroundSenderThreadDrainsTheRest() {
        let sendCounter = AtomicWord.allocate(0)
        defer { sendCounter.deallocate() }
        let total = SatelliteSender.maxPerCall + 4
        let state = OverflowTrackingState(expectedTotal: total)
        let sender = makeKeyedSender(sendCounter: sendCounter) { _, _, count, _, _, _ in
            state.recordSend(count: count)
        }
        defer {
            state.release.signal()
            _ = sender.close()
        }
        let session = sender.currentSession
        Thread {
            state.holderThread.set(ObjectIdentifier(Thread.current))
            _ = sender.send(session: session, msgType: ProtocolConstants.msgInput, payloadCount: 4) { $0[0] = 0 }
            state.holderDone.signal()
        }.start()
        XCTAssertEqual(state.entered.wait(timeout: .now() + 2), .success)

        for idx in 1 ..< total {
            XCTAssertTrue(sender.send(session: session, msgType: ProtocolConstants.msgInput, payloadCount: 4) {
                $0[0] = UInt8(truncatingIfNeeded: idx)
            })
        }
        state.release.signal()
        XCTAssertEqual(state.holderDone.wait(timeout: .now() + 2), .success)
        XCTAssertEqual(state.allDelivered.wait(timeout: .now() + 2), .success, "sender thread must drain items past maxPerCall")
        XCTAssertEqual(Int(state.holderSends.current()), SatelliteSender.maxPerCall)
        XCTAssertEqual(Int(state.overflowSends.current()), total - SatelliteSender.maxPerCall)
        XCTAssertGreaterThanOrEqual(sender.senderThreadWakeupCount, 1)
    }

    /// N3: `sendDeferred` never takes the turn on the calling thread and hands
    /// directly to the `.userInteractive` background sender thread.
    func testSendDeferredNeverTakesTurnOnCallingThread() {
        let sendCounter = AtomicWord.allocate(0)
        defer { sendCounter.deallocate() }
        let callerThread = ObjectIdentifier(Thread.current)
        let delivered = DispatchSemaphore(value: 0)
        let ranOnDifferentThread = AtomicBool(false)
        let sender = makeKeyedSender(sendCounter: sendCounter) { _, _, count, _, _, _ in
            if ObjectIdentifier(Thread.current) != callerThread {
                ranOnDifferentThread.set(true)
            }
            delivered.signal()
            return count
        }
        defer { _ = sender.close() }

        let ok = sender.sendDeferred(
            session: sender.currentSession,
            msgType: ProtocolConstants.msgBattery,
            payloadCount: ProtocolConstants.batteryPayloadBytes
        ) { out in
            out[0] = 0
            out[1] = 80
            out[2] = BatteryStatus.discharging.rawValue
        }
        XCTAssertTrue(ok)
        XCTAssertEqual(delivered.wait(timeout: .now() + 2), .success, "background sender thread must send deferred datagram")
        XCTAssertTrue(ranOnDifferentThread.get(), "sendDeferred must never run sendto on the calling thread")
        XCTAssertEqual(sender.senderThreadWakeupCount, 1)
    }

    /// N4: oversize payloads are refused and the once-per-session log latch resets on `rekey()`.
    func testOversizePayloadIsRefusedAndRekeyResetsLogLatch() {
        let sendCounter = AtomicWord.allocate(0)
        defer { sendCounter.deallocate() }
        let sends = AtomicCounter()
        let sender = makeKeyedSender(sendCounter: sendCounter) { _, _, count, _, _, _ in
            sends.increment()
            return count
        }
        defer { _ = sender.close() }

        XCTAssertFalse(sender.isOversizeLogged)
        let refused = sender.send(
            session: sender.currentSession,
            msgType: ProtocolConstants.msgMicAudio,
            payloadCount: ProtocolConstants.udpMaxInnerPayloadBytes + 1
        ) { _ in }
        XCTAssertFalse(refused)
        XCTAssertTrue(sender.isOversizeLogged)
        XCTAssertEqual(sends.current(), 0)

        let fresh = SessionGeneration(key: SymmetricKey(data: Data(repeating: 0x55, count: 32)), token: 99)
        sender.rekey(generation: fresh)
        XCTAssertFalse(sender.isOversizeLogged, "rekey must reset the oversize log latch (N4)")
    }

    func testRefusedSendtoSpendsCounterAndDoesNotIncrementWireTally() {
        let sendCounter = AtomicWord.allocate(0)
        defer { sendCounter.deallocate() }
        let tally = WireTally()
        let attempts = AtomicCounter()
        let sender = makeKeyedSender(sendCounter: sendCounter, tally: tally) { _, _, count, _, _, _ in
            let attempt = attempts.incrementAndGet()
            if attempt == 1 {
                return -1
            }
            return count
        }
        defer { _ = sender.close() }

        let session = sender.currentSession
        XCTAssertTrue(sender.send(session: session, msgType: ProtocolConstants.msgInput, payloadCount: 4) { $0[0] = 1 })
        XCTAssertTrue(sender.send(session: session, msgType: ProtocolConstants.msgInput, payloadCount: 4) { $0[0] = 2 })
        XCTAssertEqual(attempts.current(), 2)
        XCTAssertEqual(UInt64(bitPattern: sendCounter.load()), 2, "failed sendto still burns its counter")
        XCTAssertEqual(tally.counts().sent[.input], 1, "only the succeeded datagram is counted")
    }

    func testIdleSenderThreadHasZeroWakeupsAcrossDirectSendsAndQuietWindow() {
        let sendCounter = AtomicWord.allocate(0)
        defer { sendCounter.deallocate() }
        let sends = AtomicCounter()
        let sender = makeKeyedSender(sendCounter: sendCounter) { _, _, count, _, _, _ in
            sends.increment()
            return count
        }
        defer { _ = sender.close() }

        let session = sender.currentSession
        for frame in 0 ..< 200 {
            XCTAssertTrue(sender.send(session: session, msgType: ProtocolConstants.msgInput, payloadCount: 4) {
                $0[0] = UInt8(truncatingIfNeeded: frame)
            })
        }
        Thread.sleep(forTimeInterval: 0.15)
        XCTAssertEqual(sends.current(), 200)
        XCTAssertEqual(sender.senderThreadWakeupCount, 0, "sender thread must stay asleep with 0 periodic wakeups")
    }

    func testMultiProducerCrossfirePreservesPerTokenMonotonicCountersAndOrder() throws {
        let sendCounter = AtomicWord.allocate(0)
        defer { sendCounter.deallocate() }
        let captured = TestLockedBox<[Data]>([])
        let sender = makeKeyedSender(sendCounter: sendCounter, capacity: 256) { _, bytes, count, _, _, _ in
            if let bytes, count > 0 {
                captured.mutate { $0.append(Data(bytes: bytes, count: count)) }
            }
            return count
        }
        defer { _ = sender.close() }

        let keys = makeCrossfireKeys(count: 12)
        runCrossfireTraffic(sender: sender, keys: keys, producers: 4, framesEach: 150)

        var lastCounterByToken: [UInt32: UInt32] = [:]
        for datagram in captured.get() {
            let header = try XCTUnwrap(PacketCodec.parse(datagram)?.header)
            let key = try XCTUnwrap(keys[header.token])
            let opened = DataPlaneTestHelpers.openUplink(datagram, key: key, token: header.token)
            XCTAssertEqual(opened?.counter, header.counter, "datagram must open only under its own generation's key")
            XCTAssertGreaterThan(header.counter, lastCounterByToken[header.token] ?? 0)
            lastCounterByToken[header.token] = header.counter
        }
    }
}

private final class OverflowTrackingState: @unchecked Sendable {
    let entered = DispatchSemaphore(value: 0)
    let release = DispatchSemaphore(value: 0)
    let holderDone = DispatchSemaphore(value: 0)
    let allDelivered = DispatchSemaphore(value: 0)
    let holderThread = TestLockedBox<ObjectIdentifier?>(nil)
    let holderSends = AtomicCounter()
    let overflowSends = AtomicCounter()
    private let firstCall = AtomicBool(false)
    private let totalSends = AtomicCounter()
    private let expectedTotal: Int

    init(expectedTotal: Int) {
        self.expectedTotal = expectedTotal
    }

    func recordSend(count: Int) -> Int {
        if ObjectIdentifier(Thread.current) == holderThread.get() {
            holderSends.increment()
        } else {
            overflowSends.increment()
        }
        if !firstCall.getAndSet(true) {
            entered.signal()
            _ = release.wait(timeout: .now() + 2)
        }
        if Int(totalSends.incrementAndGet()) == expectedTotal {
            allDelivered.signal()
        }
        return count
    }
}

private func makeCrossfireKeys(count: Int) -> [UInt32: SymmetricKey] {
    var keys: [UInt32: SymmetricKey] = [DataPlaneTestHelpers.testToken: DataPlaneTestHelpers.testKey]
    for gen in 1 ... count {
        keys[UInt32(gen)] = SymmetricKey(data: Data(repeating: UInt8(gen + 10), count: 32))
    }
    return keys
}

private func runCrossfireTraffic(
    sender: SatelliteSender,
    keys: [UInt32: SymmetricKey],
    producers: Int,
    framesEach: Int
) {
    let group = DispatchGroup()
    for producer in 0 ..< producers {
        group.enter()
        Thread {
            for seq in 0 ..< framesEach {
                _ = sender.send(
                    session: sender.currentSession,
                    msgType: ProtocolConstants.msgInput,
                    payloadCount: 4
                ) { out in
                    out[0] = UInt8(producer)
                    out[1] = UInt8(truncatingIfNeeded: seq)
                }
            }
            group.leave()
        }.start()
    }
    for token in 1 ... UInt32(keys.count - 1) {
        let key = keys[token] ?? DataPlaneTestHelpers.testKey
        sender.rekey(generation: SessionGeneration(key: key, token: token))
    }
    XCTAssertEqual(group.wait(timeout: .now() + 15), .success)
    sender.flush()
}

private func makeKeyedSender(
    sendCounter: AtomicWord,
    tally: WireTally = WireTally(),
    capacity: Int = SatelliteSender.defaultCapacity,
    sendDatagram: @escaping SocketSend
) -> SatelliteSender {
    let sender = SatelliteSender(
        capacity: capacity,
        sendCounterWord: sendCounter,
        tally: tally,
        sendDatagram: sendDatagram
    )
    var dest = sockaddr_in()
    dest.sin_family = sa_family_t(AF_INET)
    dest.sin_port = UInt16(9).bigEndian
    _ = inet_pton(AF_INET, "127.0.0.1", &dest.sin_addr)
    let gen = SessionGeneration(key: DataPlaneTestHelpers.testKey, token: DataPlaneTestHelpers.testToken)
    sender.rekey(generation: gen)
    _ = sender.open(fd: 0, dest: dest)
    return sender
}
