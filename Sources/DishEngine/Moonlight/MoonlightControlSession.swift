// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.
//
// The Moonlight control stream (`X-19` direct ENet input send):
//   * `EnetClient`, outbound `MoonlightControlCipher`, and outbound control
//     sequence state are serialized strictly under `TurnQueue`'s `taken` token.
//   * Hot input senders (`ControllerMulti`, `Motion`, `Touch`, `Keyboard`,
//     `Mouse*`, `Utf8Text`) write into a 128-byte-aligned `MoonlightOutboundRing`
//     cell and take the turn directly on the calling thread, coalescing up to
//     `maxPerCall` packets into a single UDP flush per turn and waking the RX
//     thread ONLY on overflow (`!takeTurn()`).
//   * Cold / low-QoS senders (`Arrival`, atomic weight-2 `Replug`, `Battery`
//     [`.utility`], `RequestIdr`, `InvalidateRefFrames`, `FrameFecStatus`) use
//     deferred hand-off (`leave()` + wake) so low-QoS callers never hold `taken`.
//   * RX `poll()`, inbound AES-GCM decryption, and event / link callbacks run
//     strictly OUTSIDE `taken`. ZERO locks on `.input`, `.hidReader`, `.send`,
//     `.moonlightUdp`, `.heartbeat`, or `.feedback`.

import Darwin
import DishCore
import Foundation

final class MoonlightControlSession: MoonlightLiveSession {
    enum State: Int, Equatable {
        case idle = 0
        case connecting = 1
        case connected = 2
        case closed = 3
    }

    static let handshakeTimeoutMs: Int64 = 5000
    static let handshakePollMs: Int64 = 100
    static let pingIntervalMs: Int64 = 500
    static let defaultRingCapacity = 256
    /// Calibrated for macOS coalesced ENet turns (1 flush syscall for up to 8
    /// packets, ~25 us max donated work; weight-2 `Replug` counts as 2).
    static let maxPerCall = 8
    static let maxRxPerStep = 16
    static let defaultTerminationAckTimeoutMs: Int64 = 200
    static let eventQueueKey = DispatchSpecificKey<UInt8>()
    private static let rxRingCapacity = 1024
    private static let enetJoinSeconds = 2.0

    let transport: any MoonlightControlTransport
    let now: @Sendable () -> Int64
    let onEvent: @Sendable (MoonlightEvent) -> Void
    let onClosed: @Sendable () -> Void
    let onLinkChanged: (@Sendable (Bool) -> Void)?
    let eventQueue: DispatchQueue
    let outbound: TurnQueue<MoonlightOutboundRing>
    let proto: MoonlightProtocolState
    let rxRing = LockFreeObjectRing<InboundDatagramBox>(capacity: rxRingCapacity)
    let atomics = MoonlightControlAtomics()
    let flags = MoonlightControlFlags()
    let cachedRoundTripMs = AtomicInt(-1)
    let disconnectReasonBox = WaitFreeBox<DisconnectReasonBox>(nil, name: "moonlight.disconnectReason")
    let inboundCipherBox = WaitFreeBox<InboundCipherBox>(nil, name: "moonlight.inboundCipher")
    let loopDrained = DispatchGroup()
    let finishDrained = DispatchGroup()
    let wakeReadFd: Int32
    let wakeWriteFd: Int32
    let terminationAckTimeoutMs: Int64

    convenience init(
        rikey: Data,
        connectData: UInt32,
        transport: any MoonlightControlTransport,
        now: @escaping @Sendable () -> Int64,
        random: @escaping @Sendable () -> UInt32 = { UInt32.random(in: 0 ... UInt32.max) },
        onEvent: @escaping @Sendable (MoonlightEvent) -> Void,
        onClosed: @escaping @Sendable () -> Void,
        hooks: MoonlightControlHooks = MoonlightControlHooks()
    ) {
        self.init(
            cipher: .aesGcm(rikey: rikey),
            connectData: connectData,
            transport: transport,
            now: now,
            random: random,
            onEvent: onEvent,
            onClosed: onClosed,
            hooks: hooks
        )
    }

    init(
        cipher: MoonlightControlCipher,
        connectData: UInt32,
        transport: any MoonlightControlTransport,
        now: @escaping @Sendable () -> Int64,
        random: @escaping @Sendable () -> UInt32,
        onEvent: @escaping @Sendable (MoonlightEvent) -> Void,
        onClosed: @escaping @Sendable () -> Void,
        hooks: MoonlightControlHooks = MoonlightControlHooks()
    ) {
        self.transport = transport
        self.now = now
        self.onEvent = onEvent
        self.onClosed = onClosed
        onLinkChanged = hooks.onLinkChanged
        terminationAckTimeoutMs = hooks.terminationAckTimeoutMs
        let queue = ThreadRole.moonlightUdp.queue(label: "dish.moonlight.events", qos: .userInteractive)
        queue.setSpecific(key: Self.eventQueueKey, value: 1)
        eventQueue = queue
        outbound = TurnQueue(ring: MoonlightOutboundRing(capacity: Self.defaultRingCapacity))
        let enet = EnetClient(connectData: connectData, now: now, random: random)
        proto = MoonlightProtocolState(enet: enet, cipher: cipher, onBeforeFlushForTesting: hooks.onBeforeFlushForTesting)
        flags.hasKey.set(cipher.hasKey)
        if cipher.hasKey {
            inboundCipherBox.store(InboundCipherBox(cipher))
        }
        let (readFd, writeFd) = openNonBlockingWakePipe()
        wakeReadFd = readFd
        wakeWriteFd = writeFd
        transport.setOnDatagram { [weak self] datagram in self?.received(datagram) }
    }

    deinit {
        stop()
        waitForLoopDrain()
        if wakeWriteFd >= 0 {
            Darwin.close(wakeWriteFd)
        }
        if wakeReadFd >= 0 {
            Darwin.close(wakeReadFd)
        }
        atomics.deallocate()
    }

    var state: State {
        State(rawValue: Int(atomics.stateWord.load())) ?? .closed
    }

    var isConnected: Bool {
        flags.connected.get() && !flags.stopRequested.get() && currentSession != 0
    }

    var hasKey: Bool {
        flags.hasKey.get()
    }

    var currentSession: UInt32 {
        UInt32(truncatingIfNeeded: atomics.sessionWord.load())
    }

    var overflowWakeupCount: UInt64 {
        UInt64(max(0, atomics.overflowWakeupsWord.loadRelaxed()))
    }

    var reliableSlabFallbackCount: Int {
        var count = 0
        _ = outbound.alone(
            change: { _ in count = self.proto.enet.reliableSlabFallbackCount },
            most: 0,
            takeOut: { _ in 1 },
            finish: {}
        )
        return count
    }

    var roundTripMs: Int64? {
        let ms = cachedRoundTripMs.get()
        return ms >= 0 ? Int64(ms) : nil
    }

    var linkReport: String {
        let reason = disconnectReasonBox.withValue { $0?.reason } ?? "closed"
        let acks = atomics.acksSentWord.loadRelaxed()
        let retransmits = atomics.retransmitsWord.loadRelaxed()
        let unknown = atomics.unknownCommandsWord.loadRelaxed()
        return "\(reason); acks \(acks), retransmits \(retransmits), unknown \(unknown)"
    }

    /// Sends CONNECT and waits for VERIFY_CONNECT, retransmitting until the deadline.
    func connect() async -> Bool {
        guard flags.hasKey.get(), !flags.stopRequested.get() else { return false }
        return await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
            var rejected = false
            _ = outbound.alone(
                change: { _ in
                    guard !self.flags.stopRequested.get(), self.flags.hasKey.get(), self.proto.state == .idle else {
                        rejected = true
                        return
                    }
                    self.flags.running.set(true)
                    self.proto.enter(.connecting, session: self)
                    self.proto.handshake = continuation
                    let start = self.now()
                    self.proto.handshakeDeadlineMs = start + Self.handshakeTimeoutMs
                    self.proto.nextHandshakePollMs = start + Self.handshakePollMs
                    self.ensureLoopStarted()
                    self.transport.send(self.proto.enet.connect())
                },
                most: 0,
                takeOut: { _ in 1 },
                finish: {}
            )
            if rejected {
                continuation.resume(returning: false)
            } else {
                wakeLoop()
            }
        }
    }

    private func received(_ datagram: Data) {
        _ = rxRing.enqueue(InboundDatagramBox(datagram))
        if !flags.stopRequested.get() {
            wakeLoop()
        }
    }

    var isOnLoopThread: Bool {
        let tid = atomics.loopThreadId.load()
        return tid != 0 && tid == Int64(pthread_mach_thread_np(pthread_self()))
    }

    private func ensureLoopStarted() {
        guard !flags.loopStarted.getAndSet(true) else { return }
        loopDrained.enter()
        let drained = loopDrained
        let thread = Thread { [weak self] in
            ThreadRole.send.enterThread()
            let session = self
            withExtendedLifetime(session) {
                defer {
                    session?.atomics.loopThreadId.store(0)
                    drained.leave()
                }
                guard let session else { return }
                session.atomics.loopThreadId.store(Int64(pthread_mach_thread_np(pthread_self())))
                session.runEnetLoop()
            }
        }
        thread.name = "dish.moonlight.enet"
        thread.qualityOfService = .userInteractive
        thread.start()
    }

    func waitForLoopDrain() {
        guard flags.loopStarted.get(), !isOnLoopThread else { return }
        if loopDrained.wait(timeout: .now()) == .success {
            return
        }
        blockingRegion("moonlight.enetJoin")
        _ = loopDrained.wait(timeout: .now() + Self.enetJoinSeconds)
    }

    func drainEventQueue() {
        guard DispatchQueue.getSpecific(key: Self.eventQueueKey) == nil else { return }
        let group = DispatchGroup()
        group.enter()
        eventQueue.async { group.leave() }
        if group.wait(timeout: .now()) == .timedOut {
            blockingRegion("moonlight.eventDrain")
            _ = group.wait(timeout: .now() + Self.enetJoinSeconds)
        }
    }
}

// MARK: - Teardown, tick & test flushing

extension MoonlightControlSession {

    /// Non-blocking first half of teardown safe for `@MainActor`: closes admission,
    /// flags stop, and sends early wake to exit `poll()` immediately.
    func beginStop() {
        let firstStop = !flags.stopRequested.getAndSet(true)
        guard firstStop else { return }
        flags.connected.set(false)
        flags.running.set(false)
        wakeLoop()
        if !flags.loopStarted.get() {
            atomics.stateWord.store(Int64(State.closed.rawValue))
            atomics.sessionWord.store(0)
        }
    }

    /// Blocking second half of teardown run off `@MainActor`.
    func finishStop(sendTermination: Bool = true) {
        beginStop()
        guard !flags.finishClaimed.getAndSet(true) else {
            if !isOnLoopThread, finishDrained.wait(timeout: .now()) == .timedOut {
                blockingRegion("moonlight.finishStopWait")
                _ = finishDrained.wait(timeout: .now() + Self.enetJoinSeconds)
            }
            return
        }
        finishDrained.enter()
        defer { finishDrained.leave() }

        let (terminationSeq, earlyHandshake) = proto.beginTeardown(session: self, sendTermination: sendTermination)
        earlyHandshake?.resume(returning: false)
        if let termSeq = terminationSeq {
            proto.waitForTerminationAck(sequence: termSeq, session: self)
        }
        proto.finalizeDisconnect(session: self)?.resume(returning: false)
        wakeLoop()
        waitForLoopDrain()
        drainEventQueue()
        transport.close()
        wipeSensitiveState()
    }

    func finishStop() {
        finishStop(sendTermination: true)
    }

    func stop(sendTermination: Bool = true) {
        beginStop()
        finishStop(sendTermination: sendTermination)
    }

    func stop() {
        stop(sendTermination: true)
    }

    /// Heartbeat tick (`ThreadRole.heartbeat`): ZERO locks.
    func tick() {
        guard flags.connected.get(), !flags.stopRequested.get(), currentSession != 0 else { return }
        var step = MoonlightLoopStep()
        let finished = outbound.alone(
            change: { ring in self.proto.tick(ring: ring, session: self, step: &step) },
            most: Self.maxPerCall,
            takeOut: { slot in self.proto.encodeSealAndQueue(slot, session: self, allowStopping: false) },
            finish: { self.proto.flushOutgoing(transport: self.transport) }
        )
        if !finished || step.lostLink {
            if !finished {
                atomics.overflowWakeupsWord.fetchAddRelaxed(1)
            }
            wakeLoop()
        }
        dispatchOutsideTurn(step)
    }

    /// Test helper draining all pending RX datagrams and outbound items under `taken`.
    func flushEnetForTesting(timeoutSeconds _: Double = 5.0) {
        guard !flags.stopRequested.get(), !isOnLoopThread else { return }
        var step = MoonlightLoopStep()
        _ = outbound.alone(
            change: { ring in
                while let box = self.rxRing.dequeue() {
                    self.proto.processInbound(box.datagram, ring: ring, session: self, step: &step)
                }
                self.proto.drainAllOutbound(in: ring, session: self, allowStopping: false)
                self.proto.publishStats(to: self)
            },
            most: Self.maxPerCall,
            takeOut: { slot in self.proto.encodeSealAndQueue(slot, session: self, allowStopping: false) },
            finish: { self.proto.flushOutgoing(transport: self.transport) }
        )
        dispatchOutsideTurn(step)
    }

    /// Test helper draining queued host-event decryption/delivery on `eventQueue`.
    func flushEventsForTesting(timeoutSeconds: Double = 5.0) {
        guard DispatchQueue.getSpecific(key: Self.eventQueueKey) == nil else { return }
        let group = DispatchGroup()
        group.enter()
        eventQueue.async { group.leave() }
        blockingRegion("moonlight.flushEvents")
        _ = group.wait(timeout: .now() + timeoutSeconds)
    }
}
