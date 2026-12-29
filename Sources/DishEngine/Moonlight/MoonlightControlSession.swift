// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.
//
// The Moonlight control stream: the ENet handshake, the sealed reliable
// sends (pads, touch, motion, battery, keyboard, mouse, keepalive,
// termination) and the host's events back.
//
// LOCK-FREE HOT PATHS:
// `EnetClient` lives strictly on one dedicated ENet thread (`ThreadRole.send`)
// fed by a bounded lock-free MPSC `LockFreeObjectRing` and woken via a
// lifetime-owned wake pipe with Dekker sequential-consistency fences.
// Outbound packets claim their AES-GCM control sequence atomically and seal
// on the caller thread before enqueuing, and inbound payloads decrypt and
// dispatch on a dedicated serial `eventQueue`.
// ZERO locks are acquired on `.input`, `.send`, `.moonlightUdp`, `.heartbeat`,
// or `.feedback`.

import CryptoKit
import Darwin
import DishCore
import Foundation

/// The datagram plumbing under the session: a connected BSD UDP socket in production.
protocol MoonlightControlTransport: AnyObject, Sendable {
    func setOnDatagram(_ handle: @escaping @Sendable (Data) -> Void)

    func send(_ datagram: Data)

    func close()
}

/// The control stream's crypto under one session's key: the seal of an
/// outbound packet under the control sequence it claimed, and the open of a
/// host packet under the sequence it carries.
struct MoonlightControlCipher: Sendable {
    let seal: @Sendable (_ seq: UInt32, _ plaintext: Data) -> Data?
    let open: @Sendable (_ packet: Data) -> MoonlightControlPacket.Opened

    /// AES-GCM under the rikey, the key made once for the session.
    static func aesGcm(rikey: Data) -> MoonlightControlCipher {
        let key = SymmetricKey(data: rikey)
        return MoonlightControlCipher(
            seal: { seq, plaintext in MoonlightControlPacket.seal(key: key, seq: seq, plaintext: plaintext) },
            open: { packet in MoonlightControlPacket.open(key: key, packet: packet) }
        )
    }
}

/// Lock-free command item delivered through the MPSC ring to the single ENet thread.
final class EnetCommand: Sendable {
    enum Payload: Sendable {
        case connect(CheckedContinuation<Bool, Never>)
        case sendOne(Data)
        case sendPair(Data, Data)
        case datagram(Data)
        case tick(pingSealed: Data?)
        case stop(termination: Data?)
        case flush(DispatchGroup)
    }

    let payload: Payload

    init(_ payload: Payload) {
        self.payload = payload
    }
}

final class DisconnectReasonBox: Sendable {
    let reason: String

    init(_ reason: String) {
        self.reason = reason
    }
}

/// Inline value container for `MoonlightControlSession`'s padded atomic state
/// and link counters (zero extra locks or heap objects).
struct MoonlightControlAtomics: Sendable {
    let stateWord = AtomicWord.allocatePadded(Int64(MoonlightControlSession.State.idle.rawValue))
    let acksSentWord = AtomicWord.allocatePadded(0)
    let retransmitsWord = AtomicWord.allocatePadded(0)
    let unknownCommandsWord = AtomicWord.allocatePadded(0)
    let loopSleeping = AtomicWord.allocatePadded(0)
    let lastPingMsWord = AtomicWord.allocatePadded(0)
    let loopThreadId = AtomicWord.allocatePadded(0)

    func deallocate() {
        stateWord.deallocatePadded()
        acksSentWord.deallocatePadded()
        retransmitsWord.deallocatePadded()
        unknownCommandsWord.deallocatePadded()
        loopSleeping.deallocatePadded()
        lastPingMsWord.deallocatePadded()
        loopThreadId.deallocatePadded()
    }
}

final class MoonlightControlSession: Sendable {
    enum State: Int, Equatable {
        case idle = 0
        case connecting = 1
        case connected = 2
        case closed = 3
    }

    static let handshakeTimeoutMs: Int64 = 5000
    static let handshakePollMs: Int64 = 100
    static let pingIntervalMs: Int64 = 500
    private static let commandRingCapacity = 4096
    private static let enetJoinSeconds = 2.0

    let transport: any MoonlightControlTransport
    let connectData: UInt32
    let now: @Sendable () -> Int64
    let random: @Sendable () -> UInt32
    let onEvent: @Sendable (MoonlightEvent) -> Void
    let onClosed: @Sendable () -> Void
    let cipher: MoonlightControlCipher

    let eventQueue = ThreadRole.moonlightUdp.queue(label: "dish.moonlight.events", qos: .userInteractive)
    let commandRing = LockFreeObjectRing<EnetCommand>(capacity: commandRingCapacity)
    let sequencesClaimed = AtomicCounter()
    let sending = AtomicBool(false)
    let atomics = MoonlightControlAtomics()
    let cachedRoundTripMs = AtomicInt(-1)
    let disconnectReasonBox = WaitFreeBox<DisconnectReasonBox>(nil, name: "moonlight.disconnectReason")

    let loopStarted = AtomicBool(false)
    let loopStopped = AtomicBool(false)
    let tickQueued = AtomicBool(false)
    let loopDrained = DispatchGroup()
    let wakeReadFd: Int32
    let wakeWriteFd: Int32

    var stateWord: AtomicWord {
        atomics.stateWord
    }

    var acksSentWord: AtomicWord {
        atomics.acksSentWord
    }

    var retransmitsWord: AtomicWord {
        atomics.retransmitsWord
    }

    var unknownCommandsWord: AtomicWord {
        atomics.unknownCommandsWord
    }

    var loopSleeping: AtomicWord {
        atomics.loopSleeping
    }

    var lastPingMsWord: AtomicWord {
        atomics.lastPingMsWord
    }

    var loopThreadId: AtomicWord {
        atomics.loopThreadId
    }

    convenience init(
        rikey: Data,
        connectData: UInt32,
        transport: any MoonlightControlTransport,
        now: @escaping @Sendable () -> Int64,
        random: @escaping @Sendable () -> UInt32 = { UInt32.random(in: 0 ... UInt32.max) },
        onEvent: @escaping @Sendable (MoonlightEvent) -> Void,
        onClosed: @escaping @Sendable () -> Void
    ) {
        self.init(
            cipher: .aesGcm(rikey: rikey),
            connectData: connectData,
            transport: transport,
            now: now,
            random: random,
            onEvent: onEvent,
            onClosed: onClosed
        )
    }

    init(
        cipher: MoonlightControlCipher,
        connectData: UInt32,
        transport: any MoonlightControlTransport,
        now: @escaping @Sendable () -> Int64,
        random: @escaping @Sendable () -> UInt32,
        onEvent: @escaping @Sendable (MoonlightEvent) -> Void,
        onClosed: @escaping @Sendable () -> Void
    ) {
        self.cipher = cipher
        self.connectData = connectData
        self.transport = transport
        self.now = now
        self.random = random
        self.onEvent = onEvent
        self.onClosed = onClosed
        let (readFd, writeFd) = openNonBlockingWakePipe()
        wakeReadFd = readFd
        wakeWriteFd = writeFd
        transport.setOnDatagram { [weak self] datagram in self?.received(datagram) }
    }

    deinit {
        stop()
        if wakeWriteFd >= 0 {
            Darwin.close(wakeWriteFd)
        }
        if wakeReadFd >= 0 {
            Darwin.close(wakeReadFd)
        }
        atomics.deallocate()
    }

    var state: State {
        State(rawValue: Int(stateWord.load())) ?? .closed
    }

    var roundTripMs: Int64? {
        let ms = cachedRoundTripMs.get()
        return ms >= 0 ? Int64(ms) : nil
    }

    var linkReport: String {
        let reason = disconnectReasonBox.withValue { $0?.reason } ?? "closed"
        let acks = acksSentWord.loadRelaxed()
        let retransmits = retransmitsWord.loadRelaxed()
        let unknown = unknownCommandsWord.loadRelaxed()
        return "\(reason); acks \(acks), retransmits \(retransmits), unknown \(unknown)"
    }

    /// Sends CONNECT and waits for VERIFY_CONNECT, retransmitting until the deadline.
    func connect() async -> Bool {
        guard !loopStopped.get() else { return false }
        ensureLoopStarted()
        return await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
            if !enqueueCommand(EnetCommand(.connect(continuation))) {
                continuation.resume(returning: false)
            }
        }
    }

    // MARK: - Sends

    func sendControllerState(_ frame: MoonlightInput.PadFrame) {
        sendPlaintext(MoonlightInput.controllerMulti(frame))
    }

    func sendControllerArrival(_ arrival: MoonlightInput.PadArrival) {
        sendPlaintext(MoonlightInput.controllerArrival(arrival))
    }

    func sendControllerReplug(number: UInt8, otherPadsMask: UInt16, arrival: MoonlightInput.PadArrival) {
        let unplug = MoonlightInput.controllerMulti(MoonlightInput.PadFrame(controller: number, activeMask: otherPadsMask))
        sendPlaintextPair(unplug, MoonlightInput.controllerArrival(arrival))
    }

    func sendControllerTouch(controller: UInt8, emission: MoonlightTouchEmission) {
        let packet = MoonlightInput.controllerTouch(
            controller: controller,
            event: emission.event,
            pointerId: emission.pointerId,
            x: emission.x,
            y: emission.y,
            pressure: emission.pressure
        )
        sendPlaintext(packet)
    }

    func sendControllerMotion(controller: UInt8, type: UInt8, x: Float, y: Float, z: Float) {
        sendPlaintext(MoonlightInput.controllerMotion(controller: controller, type: type, x: x, y: y, z: z))
    }

    func sendControllerBattery(controller: UInt8, state: UInt8, percentage: UInt8) {
        sendPlaintext(MoonlightInput.controllerBattery(controller: controller, state: state, percentage: percentage))
    }

    func sendMouseMoveRel(deltaX: Int16, deltaY: Int16) {
        sendPlaintext(MoonlightInput.mouseMoveRel(deltaX: deltaX, deltaY: deltaY))
    }

    func sendMouseButton(down: Bool, button: UInt8) {
        sendPlaintext(MoonlightInput.mouseButton(down: down, button: button))
    }

    func sendMouseScroll(amount: Int16) {
        sendPlaintext(MoonlightInput.mouseScroll(amount: amount))
    }

    /// Raw control plaintext send (used by Moonlight video receiver for RFI/IDR/LTR and keyboard/abs mouse).
    func sendControlPlaintext(_ plaintext: Data) {
        sendPlaintext(plaintext)
    }

    /// Non-blocking first half of teardown safe for `@MainActor`: enqueues
    /// TERMINATION and wakes the ENet loop without joining `loopDrained`.
    func beginStop() {
        let firstStop = !loopStopped.getAndSet(true)
        guard firstStop else { return }
        let termination = sending.get() ? seal(MoonlightInput.termination()) : nil
        sending.set(false)
        if loopStarted.get() {
            _ = enqueueCommand(EnetCommand(.stop(termination: termination)))
            wakeLoop()
        } else {
            stateWord.store(Int64(State.closed.rawValue))
        }
    }

    /// Blocking second half of teardown run off `@MainActor` (joins ENet thread & closes socket).
    func finishStop() {
        waitForLoopDrain()
        transport.close()
    }

    /// Graceful synchronous teardown: TERMINATION, then the ENet disconnect, then the socket.
    func stop() {
        beginStop()
        finishStop()
    }

    /// Test helper draining all commands already enqueued on the ENet thread.
    func flushEnetForTesting(timeoutSeconds: Double = 5.0) {
        guard loopStarted.get(), !loopStopped.get(), !isOnLoopThread else { return }
        let group = DispatchGroup()
        group.enter()
        if enqueueCommand(EnetCommand(.flush(group))) {
            blockingRegion("moonlight.flushEnet")
            _ = group.wait(timeout: .now() + timeoutSeconds)
        } else {
            group.leave()
        }
    }

    /// Test helper draining queued host-event decryption/delivery on `eventQueue`.
    func flushEventsForTesting(timeoutSeconds: Double = 5.0) {
        let group = DispatchGroup()
        group.enter()
        eventQueue.async {
            group.leave()
        }
        blockingRegion("moonlight.flushEvents")
        _ = group.wait(timeout: .now() + timeoutSeconds)
    }

    /// Heartbeat tick (`ThreadRole.heartbeat`): ZERO locks, coalesced via `tickQueued`.
    /// Seals `periodicPing` on the caller thread so crypto never blocks the ENet loop
    /// and sequential callers preserve exact control-sequence FIFO order.
    func tick() {
        guard sending.get(), !loopStopped.get(), !tickQueued.getAndSet(true) else { return }
        let time = now()
        let lastPing = lastPingMsWord.load()
        var pingSealed: Data?
        if time - lastPing >= Self.pingIntervalMs {
            lastPingMsWord.store(time)
            pingSealed = seal(MoonlightInput.periodicPing())
        }
        if !enqueueCommand(EnetCommand(.tick(pingSealed: pingSealed))) {
            tickQueued.set(false)
        }
    }

    func seal(_ plaintext: Data) -> Data? {
        let seq = UInt32(truncatingIfNeeded: sequencesClaimed.incrementAndGet() &- 1)
        return cipher.seal(seq, plaintext)
    }

    func drainWakePipe() {
        guard wakeReadFd >= 0 else { return }
        withUnsafeTemporaryAllocation(byteCount: 64, alignment: 1) { scratch in
            guard let base = scratch.baseAddress else { return }
            while Darwin.read(wakeReadFd, base, 64) > 0 {}
        }
    }

    private func received(_ datagram: Data) {
        guard !loopStopped.get() else { return }
        _ = enqueueCommand(EnetCommand(.datagram(datagram)))
    }

    private func sendPlaintext(_ plaintext: Data) {
        guard sending.get(), !loopStopped.get(), let sealed = seal(plaintext) else { return }
        _ = enqueueCommand(EnetCommand(.sendOne(sealed)))
    }

    private func sendPlaintextPair(_ first: Data, _ second: Data) {
        guard sending.get(), !loopStopped.get(), let firstSealed = seal(first), let secondSealed = seal(second) else { return }
        _ = enqueueCommand(EnetCommand(.sendPair(firstSealed, secondSealed)))
    }

    private var isOnLoopThread: Bool {
        let tid = loopThreadId.load()
        return tid != 0 && tid == Int64(pthread_mach_thread_np(pthread_self()))
    }

    private func ensureLoopStarted() {
        guard !loopStarted.getAndSet(true) else { return }
        loopDrained.enter()
        let drained = loopDrained
        let threadIdWord = loopThreadId
        let thread = Thread { [weak self] in
            ThreadRole.send.enterThread()
            threadIdWord.store(Int64(pthread_mach_thread_np(pthread_self())))
            defer {
                threadIdWord.store(0)
                drained.leave()
            }
            self?.runEnetLoop()
        }
        thread.name = "dish.moonlight.enet"
        thread.qualityOfService = .userInteractive
        thread.start()
    }

    private func waitForLoopDrain() {
        guard loopStarted.get(), !isOnLoopThread else { return }
        if loopDrained.wait(timeout: .now()) == .success {
            return
        }
        blockingRegion("moonlight.enetJoin")
        _ = loopDrained.wait(timeout: .now() + Self.enetJoinSeconds)
    }

    @discardableResult
    private func enqueueCommand(_ command: EnetCommand) -> Bool {
        guard commandRing.enqueue(command) else { return false }
        atomicFenceSeqCst()
        if loopSleeping.load() != 0 {
            wakeLoop()
        }
        return true
    }

    private func wakeLoop() {
        guard wakeWriteFd >= 0 else { return }
        var byte: UInt8 = 1
        _ = Darwin.write(wakeWriteFd, &byte, 1)
    }
}
