// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import CryptoKit
import Darwin
import DishCore
import Foundation
import XCTest
@testable import DishEngine

/// Lifecycle hardening tests for `SatelliteSender` covering B1 (unkeyed
/// `session == 0` refusal, key preservation across `close()` -> `open()`, and
/// deinit key/buffer wipe) and B2 (pre-close straggler drop across `close()` ->
/// `open()`, residual item discard, leftover semaphore token drain, and stale
/// old-session discard in `rekey()` without waking the overflow sender thread).
final class SatelliteSenderLifecycleTests: XCTestCase {

    /// B1: `open()` before the first `rekey()` keeps `session == 0` and refuses
    /// every `send` / `sendDeferred` so nothing is sealed under an all-zeros key.
    func testOpenWithoutRekeyRefusesSendsAndTransmitsNothingUnderAllZerosKey() {
        let sendCounter = AtomicWord.allocate(0)
        defer { sendCounter.deallocate() }
        let sends = AtomicCounter()
        let sender = SatelliteSender(
            sendCounterWord: sendCounter,
            tally: WireTally(),
            sendDatagram: { _, _, count, _, _, _ in
                sends.increment()
                return count
            }
        )
        defer { _ = sender.close() }
        _ = sender.open(fd: 0, dest: loopbackDest())

        XCTAssertEqual(sender.currentSession, 0)
        XCTAssertFalse(sender.send(session: 0, msgType: ProtocolConstants.msgInput, payloadCount: 4) { $0[0] = 1 })
        XCTAssertFalse(sender.sendDeferred(session: 0, msgType: ProtocolConstants.msgHeartbeat, payloadCount: 0) { _ in })
        // Even a bogus non-zero session stamp must be dropped inside sealAndSend while unkeyed.
        _ = sender.send(session: 1, msgType: ProtocolConstants.msgInput, payloadCount: 4) { $0[0] = 2 }
        sender.flush()
        XCTAssertEqual(sends.current(), 0, "unkeyed sender must never transmit datagrams")
        XCTAssertEqual(UInt64(bitPattern: sendCounter.load()), 0)
    }

    /// B1: `close()` preserves the session key across socket swaps (`close()` ->
    /// `open()`), while `deinit` drops the session key reference and `secureZero`
    /// wipes raw buffers.
    func testClosePreservesKeyAcrossReopenAndDeinitReleasesKeyMaterial() throws {
        let sendCounter = AtomicWord.allocate(0)
        defer { sendCounter.deallocate() }
        let captured = TestLockedBox<[Data]>([])
        weak var weakGeneration: SessionGeneration?

        do {
            let sender = SatelliteSender(
                sendCounterWord: sendCounter,
                tally: WireTally(),
                sendDatagram: { _, bytes, count, _, _, _ in
                    if let bytes, count > 0 {
                        captured.mutate { $0.append(Data(bytes: bytes, count: count)) }
                    }
                    return count
                }
            )
            do {
                let gen = SessionGeneration(key: DataPlaneTestHelpers.testKey, token: DataPlaneTestHelpers.testToken)
                weakGeneration = gen
                sender.rekey(generation: gen)
            }
            _ = sender.open(fd: 10, dest: loopbackDest())
            XCTAssertTrue(sender.send(session: sender.currentSession, msgType: ProtocolConstants.msgInput, payloadCount: 4) { $0[0] = 1 })

            XCTAssertEqual(sender.close(), 10)
            XCTAssertNotNil(weakGeneration, "close() must preserve the session key across socket re-opens")

            _ = sender.open(fd: 11, dest: loopbackDest())
            XCTAssertTrue(sender.send(session: sender.currentSession, msgType: ProtocolConstants.msgInput, payloadCount: 4) { $0[0] = 2 })
            XCTAssertEqual(sender.close(), 11)
        }

        XCTAssertNil(weakGeneration, "deinit must release SessionGeneration (allowing CryptoKit SecureBytes to wipe the key)")
        let datagrams = captured.get()
        XCTAssertEqual(datagrams.count, 2)
        XCTAssertEqual(try XCTUnwrap(DataPlaneTestHelpers.openUplink(datagrams[0])).counter, 1)
        XCTAssertEqual(try XCTUnwrap(DataPlaneTestHelpers.openUplink(datagrams[1])).counter, 2)
    }

    func testSecureZeroWipesRawKeyBufferInPlace() {
        let size = ProtocolConstants.cryptoKeySize
        let buffer = UnsafeMutableRawPointer.allocate(byteCount: size, alignment: 8)
        defer { buffer.deallocate() }
        buffer.initializeMemory(as: UInt8.self, repeating: 0xA5, count: size)
        secureZero(buffer, count: size)
        let bytes = UnsafeRawBufferPointer(start: buffer, count: size)
        XCTAssertTrue(bytes.allSatisfy { $0 == 0 }, "secureZero must wipe every byte to zero")
    }

    /// B2: pre-`close()` stragglers and `> maxPerCall` residual ring items must
    /// never transmit on a subsequent `open()` without `rekey()`.
    func testPreCloseStragglersAndResidualsAcrossCloseThenOpenTransmitNothing() {
        let sendCounter = AtomicWord.allocate(0)
        defer { sendCounter.deallocate() }
        let gate = StallGate()
        let fdsSeen = TestLockedBox<[Int32]>([])
        let sender = SatelliteSender(
            sendCounterWord: sendCounter,
            tally: WireTally(),
            sendDatagram: { fd, _, count, _, _, _ in
                fdsSeen.mutate { $0.append(fd) }
                gate.stallFirstCall()
                return count
            }
        )
        defer {
            gate.release.signal()
            _ = sender.close()
        }
        sender.rekey(generation: SessionGeneration(key: DataPlaneTestHelpers.testKey, token: DataPlaneTestHelpers.testToken))
        _ = sender.open(fd: 10, dest: loopbackDest())
        let oldSession = sender.currentSession

        gate.launchHolder(sender: sender, session: oldSession)
        leaveStaleSlots(on: sender, session: oldSession, count: SatelliteSender.maxPerCall * 3)
        let closeDone = DispatchSemaphore(value: 0)
        Thread {
            _ = sender.close()
            closeDone.signal()
        }.start()
        gate.release.signal()
        XCTAssertEqual(gate.holderDone.wait(timeout: .now() + 2), .success)
        XCTAssertEqual(closeDone.wait(timeout: .now() + 2), .success)

        leaveStaleSlots(on: sender, session: oldSession, count: 1)
        _ = sender.open(fd: 20, dest: loopbackDest())
        XCTAssertNotEqual(sender.currentSession, oldSession, "close() must bump session when closing an open keyed socket")
        _ = sender.send(session: oldSession, msgType: ProtocolConstants.msgInput, payloadCount: 4) { $0[0] = 99 }
        sender.flush()
        XCTAssertFalse(fdsSeen.get().contains(20), "pre-close stragglers must never transmit on the reopened socket")
    }

    /// B2: repeated `open()` / `close()` cycles after overflow bursts drain
    /// leftover semaphore tokens so reopened sender threads never wake spuriously.
    func testRepeatedOpenCloseAfterOverflowBurstsLeaveZeroSpuriousWakeups() {
        let sendCounter = AtomicWord.allocate(0)
        defer { sendCounter.deallocate() }
        let sender = SatelliteSender(
            sendCounterWord: sendCounter,
            tally: WireTally(),
            sendDatagram: { _, _, count, _, _, _ in count }
        )
        defer { _ = sender.close() }
        sender.rekey(generation: SessionGeneration(key: DataPlaneTestHelpers.testKey, token: DataPlaneTestHelpers.testToken))

        for cycle in 0 ..< 5 {
            _ = sender.open(fd: Int32(cycle + 1), dest: loopbackDest())
            let session = sender.currentSession
            for _ in 0 ..< 8 {
                _ = sender.sendDeferred(session: session, msgType: ProtocolConstants.msgHeartbeat, payloadCount: 0) { _ in }
            }
            _ = sender.close()
        }

        let wakeupsBefore = sender.senderThreadWakeupCount
        _ = sender.open(fd: 99, dest: loopbackDest())
        let session = sender.currentSession
        for _ in 0 ..< 20 {
            XCTAssertTrue(sender.send(session: session, msgType: ProtocolConstants.msgInput, payloadCount: 4) { $0[0] = 1 })
        }
        Thread.sleep(forTimeInterval: 0.08)
        XCTAssertEqual(
            sender.senderThreadWakeupCount,
            wakeupsBefore,
            "drained semaphore tokens must cause 0 spurious sender thread wakeups after reopen"
        )
    }

    /// B2: `rekey()` racing a stalled turn holder drops queued old-session
    /// items so none are ever sealed under the new generation's key.
    func testRekeyUnderContentionDropsOldSessionItemsWithoutSealingUnderNewKey() {
        let sendCounter = AtomicWord.allocate(0)
        defer { sendCounter.deallocate() }
        let gate = StallGate()
        let tokensSeen = TestLockedBox<[UInt32]>([])
        let sender = SatelliteSender(
            sendCounterWord: sendCounter,
            tally: WireTally(),
            sendDatagram: { _, bytes, count, _, _, _ in
                if let bytes, count >= ProtocolConstants.headerSize,
                   let header = PacketCodec.parse(Data(bytes: bytes, count: count))?.header
                {
                    tokensSeen.mutate { $0.append(header.token) }
                }
                gate.stallFirstCall()
                return count
            }
        )
        defer {
            gate.release.signal()
            _ = sender.close()
        }
        sender.rekey(generation: SessionGeneration(key: DataPlaneTestHelpers.testKey, token: 0x1111))
        _ = sender.open(fd: 5, dest: loopbackDest())
        let oldSession = sender.currentSession

        gate.launchHolder(sender: sender, session: oldSession)
        leaveStaleSlots(on: sender, session: oldSession, count: SatelliteSender.maxPerCall * 3)
        let rekeyDone = DispatchSemaphore(value: 0)
        Thread {
            sender.rekey(generation: SessionGeneration(key: SymmetricKey(data: Data(repeating: 0x99, count: 32)), token: 0x2222))
            rekeyDone.signal()
        }.start()
        Thread.sleep(forTimeInterval: 0.02)
        gate.release.signal()
        XCTAssertEqual(gate.holderDone.wait(timeout: .now() + 2), .success)
        XCTAssertEqual(rekeyDone.wait(timeout: .now() + 2), .success)
        XCTAssertFalse(tokensSeen.get().contains(0x2222), "old-session items must never be sealed under the new key")
    }

    /// B2: `rekey()` discards `> maxPerCall` queued old-session items immediately
    /// before bumping `session`, without waking the overflow sender thread.
    func testRekeyDiscardsMoreThanMaxPerCallStaleItemsWithoutWakingSenderThread() {
        let sendCounter = AtomicWord.allocate(0)
        defer { sendCounter.deallocate() }
        let sends = AtomicCounter()
        let sender = SatelliteSender(
            sendCounterWord: sendCounter,
            tally: WireTally(),
            sendDatagram: { _, _, count, _, _, _ in
                sends.increment()
                return count
            }
        )
        defer { _ = sender.close() }
        sender.rekey(generation: SessionGeneration(key: DataPlaneTestHelpers.testKey, token: 0x1111))
        _ = sender.open(fd: 5, dest: loopbackDest())
        leaveStaleSlots(on: sender, session: sender.currentSession, count: SatelliteSender.maxPerCall * 3)

        sender.rekey(generation: SessionGeneration(key: SymmetricKey(data: Data(repeating: 0xAA, count: 32)), token: 0x3333))
        Thread.sleep(forTimeInterval: 0.05)
        XCTAssertEqual(sends.current(), 0, "queued old-session items must be discarded, not transmitted")
        XCTAssertEqual(sender.senderThreadWakeupCount, 0, "rekey() must discard stale items without waking sender thread")
    }
}

private final class StallGate: @unchecked Sendable {
    let entered = DispatchSemaphore(value: 0)
    let release = DispatchSemaphore(value: 0)
    let holderDone = DispatchSemaphore(value: 0)
    private let firstCall = AtomicBool(false)

    func stallFirstCall() {
        if !firstCall.getAndSet(true) {
            entered.signal()
            _ = release.wait(timeout: .now() + 2)
        }
    }

    func launchHolder(sender: SatelliteSender, session: UInt32) {
        Thread {
            _ = sender.send(session: session, msgType: ProtocolConstants.msgInput, payloadCount: 4) { $0[0] = 0 }
            self.holderDone.signal()
        }.start()
        XCTAssertEqual(entered.wait(timeout: .now() + 2), .success)
    }
}

private func leaveStaleSlots(on sender: SatelliteSender, session: UInt32, count: Int) {
    for idx in 0 ..< count {
        _ = sender.outbound.leave { slot in
            slot.session = session
            slot.msgType = ProtocolConstants.msgInput
            slot.innerCount = UInt16(ProtocolConstants.innerHeaderSize + 4)
            slot.datagramBase.storeBytes(of: UInt8(truncatingIfNeeded: idx), toByteOffset: 16, as: UInt8.self)
        }
    }
}

private func loopbackDest() -> sockaddr_in {
    var dest = sockaddr_in()
    dest.sin_family = sa_family_t(AF_INET)
    dest.sin_port = UInt16(9).bigEndian
    _ = inet_pton(AF_INET, "127.0.0.1", &dest.sin_addr)
    return dest
}
