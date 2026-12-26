// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import CryptoKit
import Darwin
import DishAtomics
import DishCore
import Foundation

/// The key and token one session PUT installed, as one object, so a re-key
/// swaps both at once.
final class SessionGeneration: Sendable {
    /// Before any PUT, while the socket is closed: nothing is sent under it.
    static let unkeyed = SessionGeneration(key: SymmetricKey(data: Data(count: ProtocolConstants.cryptoKeySize)), token: 0)

    let key: SymmetricKey
    let token: UInt32

    init(key: SymmetricKey, token: UInt32) {
        self.key = key
        self.token = token
    }
}

/// `sendto`'s shape, so a test can stand in for the socket.
typealias SocketSend = (
    _ fd: Int32,
    _ bytes: UnsafeRawPointer?,
    _ count: Int,
    _ flags: Int32,
    _ address: UnsafePointer<sockaddr>?,
    _ addressLength: socklen_t
) -> Int

extension SatelliteClient {
    /// The socket's own `sendto`.
    static func systemSend(
        _ fd: Int32,
        _ bytes: UnsafeRawPointer?,
        _ count: Int,
        _ flags: Int32,
        _ address: UnsafePointer<sockaddr>?,
        _ addressLength: socklen_t
    ) -> Int {
        Darwin.sendto(fd, bytes, count, flags, address, addressLength)
    }
}

/// Cold-path control command handed to `SatelliteSendQueue`'s dedicated sender
/// thread so re-keys, socket swaps, counter placement and shutdown serialize
/// naturally with outbound sends without any lock on hot producers.
private final class SendControlCommand {
    enum Kind {
        case configure(
            fd: Int32?,
            dest: sockaddr_in?,
            generation: SessionGeneration,
            resetCounter: Bool
        )
        case placeCounter(UInt64)
        case drawMaterial
        case flush
        case stop
    }

    let kind: Kind
    let done = DispatchSemaphore(value: 0)
    var retiredFd: Int32 = -1
    var material: (key: SymmetricKey, token: UInt32, sequence: UInt64)?

    init(_ kind: Kind) {
        self.kind = kind
    }
}

/// Lock-free bounded Vyukov MPSC ring buffer + dedicated `.userInteractive` UDP
/// sender thread (`ThreadRole.send`). Hot producers (`Input`, `HidReader`,
/// `AudioCapture`, `Heartbeat`, `Main`) claim a preallocated slot via a single
/// CAS, encode directly into the slot buffer, and return with zero locks and
/// zero heap allocations. The single consumer thread owns `generation`, `fd`,
/// `dest`, and the monotonic send counter, upholding strict counter order with
/// zero cross-thread lock contention across AEAD seal and `sendto()`.
final class SatelliteSendQueue: @unchecked Sendable {

    static let defaultCapacity = 256
    private static let slotStride = ProtocolConstants.udpDatagramMaxBytes
    private static let maxDrainBatch = 64

    private let capacity: Int
    private let mask: Int64
    private let storage: UnsafeMutableRawPointer
    private let sequences: UnsafeMutablePointer<Int64>
    private let innerCounts: UnsafeMutablePointer<Int>
    private let msgTypes: UnsafeMutablePointer<UInt16>

    private let enqueuePos = AtomicWord.allocate(0)
    private let senderSleeping = AtomicWord.allocate(0)
    private let running = AtomicBool(false)
    private let stopped = DispatchGroup()

    private let wakeReadFd: Int32
    private let wakeWriteFd: Int32

    private let sendDatagram: SocketSend
    private let tally: WireTally
    private let sendCounterWord: AtomicWord

    /// Cold-path lock serializing control operations (`configure`, `stop`,
    /// `flush`, `placeCounter`, `drawMaterial`). Never touched by hot producers
    /// or by the sender thread's fast path.
    private let controlLock = TrackedLock("satellite.sendControl")
    private let controlMail = Mailbox<SendControlCommand>()

    // Owned exclusively by the single `.userInteractive` sender thread while running.
    private var dequeuePos: Int64 = 0
    private var generation = SessionGeneration.unkeyed
    private var fd: Int32 = -1
    private var dest = sockaddr_in()
    private var sendCounter: UInt64 = 0

    init(
        capacity: Int = SatelliteSendQueue.defaultCapacity,
        sendCounterWord: AtomicWord,
        tally: WireTally,
        sendDatagram: @escaping SocketSend
    ) {
        let clamped = Self.nextPowerOfTwo(max(4, capacity))
        self.capacity = clamped
        mask = Int64(clamped - 1)
        self.sendCounterWord = sendCounterWord
        self.tally = tally
        self.sendDatagram = sendDatagram

        storage = UnsafeMutableRawPointer.allocate(byteCount: clamped * Self.slotStride, alignment: 16)
        sequences = UnsafeMutablePointer<Int64>.allocate(capacity: clamped)
        innerCounts = UnsafeMutablePointer<Int>.allocate(capacity: clamped)
        msgTypes = UnsafeMutablePointer<UInt16>.allocate(capacity: clamped)
        for index in 0 ..< clamped {
            (sequences + index).initialize(to: Int64(index))
            (innerCounts + index).initialize(to: 0)
            (msgTypes + index).initialize(to: 0)
        }

        let pipes = Self.openWakePipe()
        wakeReadFd = pipes.read
        wakeWriteFd = pipes.write
    }

    deinit {
        _ = stopAndTakeFd()
        if wakeReadFd >= 0 {
            Darwin.close(wakeReadFd)
        }
        if wakeWriteFd >= 0 {
            Darwin.close(wakeWriteFd)
        }
        enqueuePos.deallocate()
        senderSleeping.deallocate()
        storage.deallocate()
        sequences.deallocate()
        innerCounts.deallocate()
        msgTypes.deallocate()
    }

    // MARK: - Hot-path lock-free producer

    /// Lock-free, zero-allocation enqueue into the bounded MPSC ring.
    /// Returns false immediately if the client is closed or the ring is full.
    @discardableResult
    func enqueue(msgType: UInt16, payloadCount: Int, encode: (UnsafeMutableRawBufferPointer) -> Void) -> Bool {
        guard running.get(), payloadCount >= 0 else { return false }
        let innerCount = ProtocolConstants.innerHeaderSize + payloadCount
        let datagramCount = ProtocolConstants.headerSize + innerCount + ProtocolConstants.authTagSize
        guard datagramCount <= ProtocolConstants.udpDatagramMaxBytes else { return false }

        var pos = enqueuePos.loadRelaxed()
        while true {
            let idx = Int(pos & mask)
            let seqWord = AtomicWord(address: sequences + idx)
            let seq = seqWord.load()
            let diff = seq &- pos
            if diff == 0 {
                if enqueuePos.compareExchange(expected: pos, desired: pos &+ 1) {
                    writeSlot(
                        idx: idx,
                        pos: pos,
                        msgType: msgType,
                        payloadCount: payloadCount,
                        innerCount: innerCount,
                        encode: encode
                    )
                    wakeIfSleeping()
                    return true
                }
            } else if diff < 0 {
                return false
            } else {
                pos = enqueuePos.loadRelaxed()
            }
        }
    }

    private func writeSlot(
        idx: Int,
        pos: Int64,
        msgType: UInt16,
        payloadCount: Int,
        innerCount: Int,
        encode: (UnsafeMutableRawBufferPointer) -> Void
    ) {
        let base = storage.advanced(by: idx * Self.slotStride)
        let inner = UnsafeMutableRawBufferPointer(
            start: base.advanced(by: ProtocolConstants.headerSize),
            count: innerCount
        )
        PacketCodec.writeInnerHeader(msgType: msgType, payloadCount: payloadCount, into: inner)
        encode(UnsafeMutableRawBufferPointer(rebasing: inner[ProtocolConstants.innerHeaderSize...]))
        innerCounts[idx] = innerCount
        msgTypes[idx] = msgType
        AtomicWord(address: sequences + idx).store(pos &+ 1)
    }

    // MARK: - Cold-path control operations

    /// Install session generation (and optionally swap socket fd/destination).
    /// Returns any retired socket fd to close after the sender thread switched.
    func configure(
        fd newFd: Int32?,
        dest newDest: sockaddr_in?,
        generation fresh: SessionGeneration,
        resetCounter: Bool
    ) -> Int32 {
        controlLock.withLock {
            startThreadIfNeededLocked()
            let op = SendControlCommand(.configure(
                fd: newFd,
                dest: newDest,
                generation: fresh,
                resetCounter: resetCounter
            ))
            dispatchControlLocked(op)
            return op.retiredFd
        }
    }

    func placeCounter(_ value: UInt64) {
        controlLock.withLock {
            guard running.get() else {
                sendCounter = value
                sendCounterWord.store(Int64(bitPattern: value))
                return
            }
            dispatchControlLocked(SendControlCommand(.placeCounter(value)))
        }
    }

    func nextSendMaterial() -> (key: SymmetricKey, token: UInt32, sequence: UInt64) {
        controlLock.withLock {
            guard running.get() else {
                sendCounter &+= 1
                sendCounterWord.store(Int64(bitPattern: sendCounter))
                return (generation.key, generation.token, sendCounter)
            }
            let op = SendControlCommand(.drawMaterial)
            dispatchControlLocked(op)
            return op.material ?? (SessionGeneration.unkeyed.key, 0, 0)
        }
    }

    /// Wait until all packets enqueued prior to this call have been sealed and sent.
    func flush() {
        controlLock.withLock {
            guard running.get() else { return }
            dispatchControlLocked(SendControlCommand(.flush))
        }
    }

    /// Stop the sender thread, join it, and return the retired socket fd (-1 if none).
    func stopAndTakeFd() -> Int32 {
        controlLock.withLock {
            guard running.get() else {
                let retired = fd
                fd = -1
                return retired
            }
            let op = SendControlCommand(.stop)
            dispatchControlLocked(op)
            stopped.wait()
            drainWakePipe()
            return op.retiredFd
        }
    }

    private func startThreadIfNeededLocked() {
        guard !running.getAndSet(true) else { return }
        drainWakePipe()
        let group = stopped
        group.enter()
        let thread = Thread { [self] in
            defer { group.leave() }
            runSenderLoop()
        }
        thread.name = "dish.satellite.send"
        thread.qualityOfService = .userInteractive
        thread.start()
    }

    private func dispatchControlLocked(_ op: SendControlCommand) {
        controlMail.post(op)
        wakeAlways()
        op.done.wait()
    }
}

// MARK: - Dedicated `.userInteractive` consumer thread

private extension SatelliteSendQueue {

    func runSenderLoop() {
        ThreadRole.send.enterThread()
        var shouldExit = false
        while !shouldExit {
            autoreleasepool {
                let processed = drainReadySlots(limit: Self.maxDrainBatch)
                if let op = controlMail.take() {
                    shouldExit = handleControl(op)
                    return
                }
                if processed == 0 {
                    sleepUntilWork()
                }
            }
        }
        running.set(false)
    }

    @discardableResult
    private func drainReadySlots(limit: Int) -> Int {
        var count = 0
        while count < limit {
            let idx = Int(dequeuePos & mask)
            let seqWord = AtomicWord(address: sequences + idx)
            guard seqWord.load() == dequeuePos &+ 1 else { break }
            sealAndSendSlot(idx: idx)
            seqWord.store(dequeuePos &+ Int64(capacity))
            dequeuePos &+= 1
            count += 1
        }
        return count
    }

    private func drainAllReadySlots() {
        while drainReadySlots(limit: Self.maxDrainBatch) > 0 {}
    }

    private func handleControl(_ op: SendControlCommand) -> Bool {
        var shouldExit = false
        switch op.kind {
        case let .configure(newFd, newDest, fresh, resetCounter):
            drainAllReadySlots()
            if let newFd {
                op.retiredFd = fd
                fd = newFd
            }
            if let newDest {
                dest = newDest
            }
            generation = fresh
            if resetCounter {
                sendCounter = 0
                sendCounterWord.store(0)
            }
        case let .placeCounter(value):
            drainAllReadySlots()
            sendCounter = value
            sendCounterWord.store(Int64(bitPattern: value))
        case .drawMaterial:
            sendCounter &+= 1
            sendCounterWord.store(Int64(bitPattern: sendCounter))
            op.material = (generation.key, generation.token, sendCounter)
        case .flush:
            drainAllReadySlots()
        case .stop:
            drainAllReadySlots()
            op.retiredFd = fd
            fd = -1
            running.set(false)
            shouldExit = true
        }
        op.done.signal()
        return shouldExit
    }

    private func sealAndSendSlot(idx: Int) {
        let activeFd = fd
        guard activeFd >= 0 else { return }
        let innerCount = innerCounts[idx]
        let msgType = msgTypes[idx]
        let datagramCount = ProtocolConstants.headerSize + innerCount + ProtocolConstants.authTagSize
        let datagram = UnsafeMutableRawBufferPointer(start: storage.advanced(by: idx * Self.slotStride), count: datagramCount)

        sendCounter &+= 1
        let sequence = sendCounter
        sendCounterWord.store(Int64(bitPattern: sequence))
        guard sequence <= UInt64(UInt32.max) else { return }

        let counter = UInt32(sequence)
        let box = UnsafeMutableRawBufferPointer(rebasing: datagram[ProtocolConstants.headerSize...])
        guard let sealed = try? SessionCrypto.seal(
            UnsafeRawBufferPointer(rebasing: box[..<innerCount]),
            into: box,
            key: generation.key,
            direction: .up,
            counter: counter,
            token: generation.token
        ) else { return }
        PacketCodec.writeHeader(token: generation.token, counter: counter, into: datagram)
        var address = dest
        blockingRegion("satellite.sendto")
        _ = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { target in
                sendDatagram(
                    activeFd,
                    UnsafeRawPointer(datagram.baseAddress),
                    ProtocolConstants.headerSize + sealed,
                    MSG_DONTWAIT,
                    target,
                    socklen_t(MemoryLayout<sockaddr_in>.size)
                )
            }
        }
        tally.sent(msgType)
    }

    private func sleepUntilWork() {
        senderSleeping.store(1)
        let nextIdx = Int(dequeuePos & mask)
        let slotReady = AtomicWord(address: sequences + nextIdx).load() == dequeuePos &+ 1
        if slotReady || controlMail.hasMail || !running.get() {
            senderSleeping.store(0)
            return
        }
        if wakeReadFd >= 0 {
            var pfd = pollfd(fd: wakeReadFd, events: Int16(POLLIN), revents: 0)
            _ = Darwin.poll(&pfd, 1, 50)
            drainWakePipe()
        } else {
            sched_yield()
        }
        senderSleeping.store(0)
    }

    private func wakeIfSleeping() {
        if senderSleeping.load() != 0, senderSleeping.exchange(0) != 0 {
            wakeAlways()
        }
    }

    private func wakeAlways() {
        guard wakeWriteFd >= 0 else { return }
        var byte: UInt8 = 1
        _ = Darwin.write(wakeWriteFd, &byte, 1)
    }

    private func drainWakePipe() {
        guard wakeReadFd >= 0 else { return }
        var byte: UInt8 = 0
        while Darwin.read(wakeReadFd, &byte, 1) > 0 {}
    }

    private static func nextPowerOfTwo(_ value: Int) -> Int {
        var power = 1
        while power < value {
            power <<= 1
        }
        return power
    }

    private static func openWakePipe() -> (read: Int32, write: Int32) {
        var fds: (Int32, Int32) = (-1, -1)
        let opened = withUnsafeMutablePointer(to: &fds) { pointer in
            pointer.withMemoryRebound(to: Int32.self, capacity: 2) { Darwin.pipe($0) }
        }
        guard opened == 0 else { return (-1, -1) }
        configureWakeFd(fds.0)
        configureWakeFd(fds.1)
        return (fds.0, fds.1)
    }

    private static func configureWakeFd(_ fd: Int32) {
        let flags = fcntl(fd, F_GETFL)
        if flags >= 0 {
            _ = fcntl(fd, F_SETFL, flags | O_NONBLOCK)
        }
        _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
    }
}
