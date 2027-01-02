// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import CryptoKit
import Darwin
import DishAtomics
import DishCore
import Foundation
import os

/// In-place ChaCha20-Poly1305 seal signature, injectable for Ruling 9A zero-alloc
/// TurnQueue tests while defaulting to `SessionCrypto.seal`.
typealias DatagramSeal = @Sendable (
    _ plaintext: UnsafeRawBufferPointer,
    _ box: UnsafeMutableRawBufferPointer,
    _ key: SymmetricKey,
    _ counter: UInt32,
    _ token: UInt32
) -> Int?

/// Every datagram one Satellite session sends. The calling thread leaves its
/// report in the unified-cell ring and takes the turn (`TurnQueue`) to seal and
/// `sendto` directly with zero wake-up hops. Contended producers return without
/// waiting while the current holder drains their report up to `maxPerCall`;
/// overflow and cold/low-QoS `sendDeferred` traffic wake the `.userInteractive`
/// background sender thread via `DispatchSemaphore` (0 Hz idle sleep).
final class SatelliteSender: @unchecked Sendable {

    static let defaultCapacity = 256
    /// Calibrated for macOS (`max(5, 1 + floor(wake / send))` ≈ 1 + 28/5 = 6):
    /// caps donated work at ~25–30 µs while keeping S8 bursts off the sender thread.
    static let maxPerCall = 6
    private static let logger = Logger(subsystem: "com.tinkernorth.dish", category: "SatelliteSender")

    let outbound: TurnQueue<DatagramRing>
    private let sendDatagram: SocketSend
    private let sealDatagram: DatagramSeal
    private let tally: WireTally
    private let sendCounterWord: AtomicWord
    private let sessionWord = AtomicWord.allocate(0)
    private let openFlag = AtomicBool(false)
    private let oversizeLogged = AtomicBool(false)
    private let handedOver = DispatchSemaphore(value: 0)
    private let stopping = AtomicBool(false)
    private let threadRunning = AtomicBool(false)
    private let stopped = DispatchGroup()
    private let senderWakeups = AtomicCounter()

    // Guarded exclusively by `outbound`'s turn: only the active holder touches these.
    private var fd: Int32 = -1
    private var dest = sockaddr_in()
    private var generation = SessionGeneration.unkeyed
    private var sendCounter: UInt64 = 0

    init(
        capacity: Int = SatelliteSender.defaultCapacity,
        sendCounterWord: AtomicWord,
        tally: WireTally,
        sendDatagram: @escaping SocketSend,
        sealDatagram: @escaping DatagramSeal = SatelliteSender.systemSeal
    ) {
        outbound = TurnQueue(ring: DatagramRing(capacity: capacity))
        self.sendCounterWord = sendCounterWord
        self.tally = tally
        self.sendDatagram = sendDatagram
        self.sealDatagram = sealDatagram
    }

    deinit {
        _ = close()
        // Wipe key reference and ring buffers only on destruction, never inside
        // close(): open() calls close() and preserves the key across socket swaps.
        generation = SessionGeneration.unkeyed
        outbound.ring.zeroAllCells()
        sessionWord.deallocate()
    }

    static func systemSeal(
        plaintext: UnsafeRawBufferPointer,
        box: UnsafeMutableRawBufferPointer,
        key: SymmetricKey,
        counter: UInt32,
        token: UInt32
    ) -> Int? {
        try? SessionCrypto.seal(plaintext, into: box, key: key, direction: .up, counter: counter, token: token)
    }

    /// The active session stamp (0 until the first `rekey`). A queued or in-flight
    /// datagram whose session ended via re-key or close is dropped before sealing.
    var currentSession: UInt32 {
        UInt32(truncatingIfNeeded: sessionWord.load())
    }

    var isOversizeLogged: Bool {
        oversizeLogged.get()
    }

    var senderThreadWakeupCount: UInt64 {
        senderWakeups.current()
    }

    // MARK: - Hot-path direct & deferred sends

    /// Enqueues a datagram and sends it directly on the calling thread unless
    /// another thread already holds the turn. Refuses unkeyed (`session == 0`),
    /// closed, oversize, counter-exhausted, or full-ring sends.
    @discardableResult
    func send(
        session: UInt32,
        msgType: UInt16,
        payloadCount: Int,
        encode: (UnsafeMutableRawBufferPointer) -> Void
    ) -> Bool {
        guard enqueue(session: session, msgType: msgType, payloadCount: payloadCount, encode: encode) else {
            return false
        }
        sendOnThisThread()
        return true
    }

    /// Same refusal rules as `send`, but skips `takeTurn()` and hands the
    /// datagram directly to the `.userInteractive` background sender thread so
    /// cold or lower-QoS callers (battery monitor, heartbeat) never hold the
    /// turn across `sendto` ahead of input threads.
    @discardableResult
    func sendDeferred(
        session: UInt32,
        msgType: UInt16,
        payloadCount: Int,
        encode: (UnsafeMutableRawBufferPointer) -> Void
    ) -> Bool {
        guard enqueue(session: session, msgType: msgType, payloadCount: payloadCount, encode: encode) else {
            return false
        }
        handedOver.signal()
        return true
    }

    // MARK: - Cold-path lifecycle

    /// Installs a socket fd and destination between two datagrams, preserving
    /// any previously installed session key and send counter. Returns the
    /// retired fd (-1 if none) for the caller to close.
    @discardableResult
    func open(fd newFd: Int32, dest newDest: sockaddr_in) -> Int32 {
        let retired = close()
        betweenDatagrams { ring in
            Self.discardAll(in: ring)
            self.fd = newFd
            self.dest = newDest
        }
        stopping.set(false)
        startSenderThread()
        openFlag.set(true)
        return retired
    }

    /// Drains pre-close datagrams, detaches the socket, bumps `session` when
    /// closing a keyed open socket so stragglers cannot leak onto a later open,
    /// joins the sender thread, and drains surplus semaphore tokens. Preserves
    /// the session key across socket swaps; returns the retired fd (-1 if none).
    @discardableResult
    func close() -> Int32 {
        openFlag.set(false)
        var retiredFd: Int32 = -1
        betweenDatagrams { ring in
            self.sendAll(in: ring)
            let wasOpen = self.fd >= 0
            retiredFd = self.fd
            self.fd = -1
            if wasOpen, self.sessionWord.loadRelaxed() != 0 {
                self.advanceSession()
            }
            Self.discardAll(in: ring)
        }
        if threadRunning.getAndSet(false) {
            stopping.set(true)
            handedOver.signal()
            blockingRegion("satellite.send.stop")
            stopped.wait()
        }
        drainHandedOverTokens()
        return retiredFd
    }

    /// Installs a fresh `(key, token)` generation between two datagrams,
    /// resetting the counter and oversize log latch and discarding old-session
    /// queued items before advancing `session` so stale bursts never wake the
    /// overflow sender thread.
    func rekey(generation fresh: SessionGeneration) {
        betweenDatagrams { ring in
            self.generation = fresh
            self.sendCounter = 0
            self.sendCounterWord.store(0)
            self.oversizeLogged.set(false)
            Self.discardAll(in: ring)
            self.advanceSession()
        }
    }

    func flush() {
        betweenDatagrams { ring in
            self.sendAll(in: ring)
        }
    }

    func placeCounter(_ value: UInt64) {
        betweenDatagrams { ring in
            self.sendAll(in: ring)
            self.sendCounter = value
            self.sendCounterWord.store(Int64(bitPattern: value))
        }
    }

    func nextSendMaterial() -> (key: SymmetricKey, token: UInt32, sequence: UInt64) {
        var drawn = (SessionGeneration.unkeyed.key, UInt32(0), UInt64(0))
        betweenDatagrams { _ in
            self.sendCounter &+= 1
            let sequence = self.sendCounter
            self.sendCounterWord.store(Int64(bitPattern: sequence))
            drawn = (self.generation.key, self.generation.token, sequence)
        }
        return drawn
    }
}

// MARK: - Internals & overflow sender thread

private extension SatelliteSender {

    func enqueue(
        session: UInt32,
        msgType: UInt16,
        payloadCount: Int,
        encode: (UnsafeMutableRawBufferPointer) -> Void
    ) -> Bool {
        guard session != 0,
              openFlag.get(),
              payloadCount >= 0,
              fits(msgType: msgType, payloadCount: payloadCount),
              UInt64(bitPattern: sendCounterWord.loadRelaxed()) < UInt64(UInt32.max) else
        {
            return false
        }
        let innerCount = ProtocolConstants.innerHeaderSize + payloadCount
        return outbound.leave { slot in
            slot.session = session
            slot.msgType = msgType
            slot.innerCount = UInt16(innerCount)
            let inner = UnsafeMutableRawBufferPointer(
                start: slot.datagramBase.advanced(by: ProtocolConstants.headerSize),
                count: innerCount
            )
            PacketCodec.writeInnerHeader(msgType: msgType, payloadCount: payloadCount, into: inner)
            encode(UnsafeMutableRawBufferPointer(rebasing: inner[ProtocolConstants.innerHeaderSize...]))
        }
    }

    func fits(msgType: UInt16, payloadCount: Int) -> Bool {
        if payloadCount <= ProtocolConstants.udpMaxInnerPayloadBytes {
            return true
        }
        if !oversizeLogged.getAndSet(true) {
            let limit = ProtocolConstants.udpMaxInnerPayloadBytes
            Self.logger.warning("SatelliteSender: refusing oversize payload (\(payloadCount) > \(limit) B, msgType \(msgType))")
        }
        return false
    }

    func sendWhatIsLeft() -> Bool {
        outbound.takeTurn(most: Self.maxPerCall) { slot in
            sealAndSend(slot)
        }
    }

    func sendOnThisThread() {
        if !sendWhatIsLeft() {
            handedOver.signal()
        }
    }

    func betweenDatagrams(_ change: (DatagramRing) -> Void) {
        let finished = outbound.alone(
            change: change,
            most: Self.maxPerCall,
            takeOut: { slot in sealAndSend(slot) }
        )
        if !finished {
            handedOver.signal()
        }
    }

    func advanceSession() {
        var next = UInt32(truncatingIfNeeded: sessionWord.loadRelaxed()) &+ 1
        if next == 0 {
            next = 1
        }
        sessionWord.store(Int64(next))
    }

    func sendAll(in ring: DatagramRing) {
        var count = 0
        while count < ring.ringCapacity, ring.consume({ slot in sealAndSend(slot) }) {
            count += 1
        }
    }

    static func discardAll(in ring: DatagramRing) {
        var count = 0
        while count < ring.ringCapacity, ring.consume({ _ in }) {
            count += 1
        }
    }

    func sealAndSend(_ slot: DatagramSlot) {
        let current = UInt32(truncatingIfNeeded: sessionWord.loadRelaxed())
        guard fd >= 0, current != 0, slot.session == current, sendCounter < UInt64(UInt32.max) else { return }
        sendCounter &+= 1
        let sequence = sendCounter
        sendCounterWord.store(Int64(bitPattern: sequence))

        let innerCount = Int(slot.innerCount)
        let msgType = slot.msgType
        let datagramCount = ProtocolConstants.headerSize + innerCount + ProtocolConstants.authTagSize
        let datagram = UnsafeMutableRawBufferPointer(start: slot.datagramBase, count: datagramCount)
        let box = UnsafeMutableRawBufferPointer(rebasing: datagram[ProtocolConstants.headerSize...])
        let plaintext = UnsafeRawBufferPointer(rebasing: box[..<innerCount])
        let counter = UInt32(sequence)
        guard let sealed = sealDatagram(plaintext, box, generation.key, counter, generation.token) else { return }

        PacketCodec.writeHeader(token: generation.token, counter: counter, into: datagram)
        let wireLength = ProtocolConstants.headerSize + sealed
        var address = dest
        blockingRegion("satellite.sendto")
        let written = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { target in
                sendDatagram(
                    fd,
                    UnsafeRawPointer(datagram.baseAddress),
                    wireLength,
                    MSG_DONTWAIT,
                    target,
                    socklen_t(MemoryLayout<sockaddr_in>.size)
                )
            }
        }
        if written == wireLength {
            tally.sent(msgType)
        }
    }

    func startSenderThread() {
        guard !threadRunning.getAndSet(true) else { return }
        let group = stopped
        group.enter()
        let thread = Thread { [self] in
            defer { group.leave() }
            runSenderThread()
        }
        thread.name = "dish.satellite.send"
        thread.qualityOfService = .userInteractive
        thread.start()
    }

    func runSenderThread() {
        ThreadRole.send.enterThread()
        while !stopping.get() {
            autoreleasepool {
                handedOver.wait()
                guard !stopping.get() else { return }
                senderWakeups.increment()
                while !sendWhatIsLeft() {}
            }
        }
    }

    func drainHandedOverTokens() {
        while handedOver.wait(timeout: .now()) == .success {}
    }
}
