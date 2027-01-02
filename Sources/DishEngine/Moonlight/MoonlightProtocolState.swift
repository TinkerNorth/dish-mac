// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Darwin
import DishCore
import Foundation

/// Mutable ENet and outbound-cipher protocol engine guarded STRICTLY by
/// `MoonlightControlSession`'s `TurnQueue` `taken` token. Every method here
/// runs exclusively inside a turn (`takeTurn` or `alone`), never concurrently.
final class MoonlightProtocolState: @unchecked Sendable {
    static let singleScratchBytes = 144
    static let scratchTotalBytes = singleScratchBytes * 2

    let enet: EnetClient
    var state = MoonlightControlSession.State.idle
    var outboundCipher: MoonlightControlCipher?
    var outboundSeq: UInt32 = 0
    var nextSession: UInt32 = 0
    var handshake: CheckedContinuation<Bool, Never>?
    var handshakeDeadlineMs: Int64 = 0
    var nextHandshakePollMs: Int64 = 0
    var announcedConnect = false
    let sealScratch: UnsafeMutableRawPointer
    let onBeforeFlushForTesting: (@Sendable () -> Void)?

    init(
        enet: EnetClient,
        cipher: MoonlightControlCipher,
        onBeforeFlushForTesting: (@Sendable () -> Void)?
    ) {
        self.enet = enet
        outboundCipher = cipher.hasKey ? cipher : nil
        self.onBeforeFlushForTesting = onBeforeFlushForTesting
        let scratch = UnsafeMutableRawPointer.allocate(byteCount: Self.scratchTotalBytes, alignment: 16)
        scratch.initializeMemory(as: UInt8.self, repeating: 0, count: Self.scratchTotalBytes)
        sealScratch = scratch
    }

    deinit {
        secureZero(sealScratch, count: Self.scratchTotalBytes)
        sealScratch.deallocate()
    }

    func encodeSealAndQueue(
        _ slot: MoonlightOutboundSlot,
        session: MoonlightControlSession,
        allowStopping: Bool
    ) -> Int {
        let current = UInt32(truncatingIfNeeded: session.atomics.sessionWord.loadRelaxed())
        let admitted = allowStopping || (session.flags.connected.get() && !session.flags.stopRequested.get())
        guard current != 0,
              slot.session == current,
              admitted,
              enet.state == .connected,
              let cipher = outboundCipher,
              cipher.hasKey else
        {
            return slot.kind == MoonlightOutboundSlot.kindReplugPair ? 2 : 1
        }
        if slot.kind == MoonlightOutboundSlot.kindReplugPair {
            queueReplugPair(slot, cipher: cipher, transport: session.transport)
            return 2
        }
        queueSingle(slot.firstPayloadReadBuffer, cipher: cipher, transport: session.transport)
        return 1
    }

    func drainAllOutbound(in ring: MoonlightOutboundRing, session: MoonlightControlSession, allowStopping: Bool) {
        var count = 0
        var consumedAny = false
        while count < ring.ringCapacity, ring.consume({ slot in
            _ = encodeSealAndQueue(slot, session: session, allowStopping: allowStopping)
            consumedAny = true
        }) {
            count += 1
        }
        if consumedAny {
            flushOutgoing(transport: session.transport)
        }
    }

    static func discardAllOutbound(in ring: MoonlightOutboundRing) {
        var count = 0
        while count < ring.ringCapacity, ring.consume({ _ in }) {
            count += 1
        }
    }

    func flushOutgoing(transport: any MoonlightControlTransport) {
        onBeforeFlushForTesting?()
        enet.flushPending { bytes in
            transport.send(bytes)
        }
    }

    func enter(_ next: MoonlightControlSession.State, session: MoonlightControlSession) {
        state = next
        session.atomics.stateWord.store(Int64(next.rawValue))
        session.flags.connected.set(next == .connected && !session.flags.stopRequested.get())
    }

    func publishStats(to session: MoonlightControlSession) {
        let stats = enet.stats
        session.atomics.acksSentWord.storeRelaxed(Int64(stats.acksSent))
        session.atomics.retransmitsWord.storeRelaxed(Int64(stats.retransmits))
        session.atomics.unknownCommandsWord.storeRelaxed(Int64(stats.unknownCommands))
        if let reason = enet.disconnectReason {
            let current = session.disconnectReasonBox.withValue { $0?.reason }
            if current != reason {
                session.disconnectReasonBox.store(DisconnectReasonBox(reason))
            }
        }
    }

    func wipeAll(ring: MoonlightOutboundRing) -> (@Sendable () -> Void)? {
        let clearHook = outboundCipher?.clear
        outboundCipher = nil
        enet.wipeBuffers { pointer, count in
            secureZero(pointer, count: count)
        }
        secureZero(sealScratch, count: Self.scratchTotalBytes)
        ring.zeroAllCells()
        return clearHook
    }
}

// MARK: - Under-turn RX, handshake, tick & packet helpers

extension MoonlightProtocolState {

    func processInbound(
        _ datagram: Data,
        ring: MoonlightOutboundRing,
        session: MoonlightControlSession,
        step: inout MoonlightLoopStep
    ) {
        let wasConnected = state == .connected
        let acks = enet.onDatagram(datagram)
        if let rtt = enet.roundTripMs {
            session.cachedRoundTripMs.set(Int(rtt))
        }
        let payloads = enet.takeReceived()
        if !payloads.isEmpty {
            step.receivedPayloads.append(contentsOf: payloads)
        }
        for ack in acks {
            session.transport.send(ack)
        }
        if state == .connecting, enet.state == .connected || enet.state == .disconnected {
            if enet.state == .connected {
                if session.flags.running.get(), !session.flags.stopRequested.get(), session.flags.hasKey.get() {
                    settleHandshake(connected: true, session: session, step: &step)
                }
            } else {
                settleHandshake(connected: false, session: session, step: &step)
            }
        }
        if wasConnected, enet.state == .disconnected {
            session.flags.running.set(false)
            enter(.closed, session: session)
            session.atomics.sessionWord.store(0)
            Self.discardAllOutbound(in: ring)
            step.lostLink = true
        }
    }

    func checkHandshakeProgress(session: MoonlightControlSession, step: inout MoonlightLoopStep) {
        guard handshake != nil else { return }
        if enet.state == .connected {
            if session.flags.running.get(), !session.flags.stopRequested.get(), session.flags.hasKey.get() {
                settleHandshake(connected: true, session: session, step: &step)
            }
            return
        }
        let time = session.now()
        if enet.state == .disconnected || time >= handshakeDeadlineMs {
            settleHandshake(connected: false, session: session, step: &step)
            return
        }
        if time >= nextHandshakePollMs {
            nextHandshakePollMs = time + MoonlightControlSession.handshakePollMs
            for datagram in enet.tick() {
                session.transport.send(datagram)
            }
        }
    }

    func settleHandshake(connected: Bool, session: MoonlightControlSession, step: inout MoonlightLoopStep) {
        let continuation = handshake
        handshake = nil
        if connected, session.flags.running.get(), !session.flags.stopRequested.get(), session.flags.hasKey.get() {
            var next = nextSession &+ 1
            if next == 0 {
                next = 1
            }
            nextSession = next
            session.atomics.sessionWord.store(Int64(next))
            enter(.connected, session: session)
            session.atomics.lastPingMsWord.store(session.now())
            if !announcedConnect {
                announcedConnect = true
                step.justConnected = true
            }
            if let continuation {
                step.settledHandshake = (continuation, true)
            }
        } else {
            session.flags.running.set(false)
            session.atomics.sessionWord.store(0)
            enter(.closed, session: session)
            if let continuation {
                step.settledHandshake = (continuation, false)
            }
        }
    }

    func tick(ring: MoonlightOutboundRing, session: MoonlightControlSession, step: inout MoonlightLoopStep) {
        guard state == .connected, session.flags.connected.get(), !session.flags.stopRequested.get() else { return }
        for datagram in enet.tick() {
            session.transport.send(datagram)
        }
        let time = session.now()
        if enet.state == .connected,
           time - session.atomics.lastPingMsWord.loadRelaxed() >= MoonlightControlSession.pingIntervalMs
        {
            session.atomics.lastPingMsWord.store(time)
            if let cipher = outboundCipher, cipher.hasKey {
                sendPeriodicPing(cipher: cipher, transport: session.transport)
            }
        }
        if enet.state == .disconnected {
            session.flags.running.set(false)
            enter(.closed, session: session)
            session.atomics.sessionWord.store(0)
            Self.discardAllOutbound(in: ring)
            step.lostLink = true
        }
        publishStats(to: session)
    }

    func sendTermination(transport: any MoonlightControlTransport) -> Bool {
        guard let cipher = outboundCipher, cipher.hasKey else { return false }
        var queued = false
        withUnsafeTemporaryAllocation(byteCount: MoonlightProtocol.terminationLength, alignment: 4) { raw in
            let written = MoonlightInput.writeTermination(into: raw)
            let seq = outboundSeq
            outboundSeq &+= 1
            let scratch = UnsafeMutableRawBufferPointer(start: sealScratch, count: Self.singleScratchBytes)
            guard let sealedLength = cipher.sealInto(seq, UnsafeRawBufferPointer(rebasing: raw[..<written]), scratch) else {
                return
            }
            let sealed = UnsafeRawBufferPointer(start: sealScratch, count: sealedLength)
            queued = enet.queueReliable(payload: sealed) { bytes in
                transport.send(bytes)
            }
            flushOutgoing(transport: transport)
        }
        return queued
    }

    func beginTeardown(
        session: MoonlightControlSession,
        sendTermination: Bool
    ) -> (UInt16?, CheckedContinuation<Bool, Never>?) {
        var terminationSeq: UInt16?
        var pendingHandshake: CheckedContinuation<Bool, Never>?
        _ = session.outbound.alone(
            change: { ring in
                session.flags.connected.set(false)
                if sendTermination, self.enet.state == .connected {
                    self.drainAllOutbound(in: ring, session: session, allowStopping: true)
                    if self.sendTermination(transport: session.transport) {
                        terminationSeq = self.enet.lastChannelReliableSequence
                    }
                }
                session.atomics.sessionWord.store(0)
                Self.discardAllOutbound(in: ring)
                if let pending = self.handshake {
                    self.handshake = nil
                    pendingHandshake = pending
                }
            },
            most: 0,
            takeOut: { _ in 1 },
            finish: {}
        )
        return (terminationSeq, pendingHandshake)
    }

    func waitForTerminationAck(sequence: UInt16, session: MoonlightControlSession) {
        guard session.terminationAckTimeoutMs > 0 else { return }
        let deadlineNs = DispatchTime.now().uptimeNanoseconds &+ UInt64(session.terminationAckTimeoutMs) &* 1_000_000
        while true {
            var acknowledged = false
            _ = session.outbound.alone(
                change: { _ in
                    while let box = session.rxRing.dequeue() {
                        let acks = self.enet.onDatagram(box.datagram)
                        _ = self.enet.takeReceived()
                        for ack in acks {
                            session.transport.send(ack)
                        }
                    }
                    acknowledged = self.enet.state == .disconnected
                        || !self.enet.hasPendingReliable(channel: EnetProtocol.dataChannel, sequence: sequence)
                    if !acknowledged {
                        for datagram in self.enet.tick() {
                            session.transport.send(datagram)
                        }
                    }
                },
                most: 0,
                takeOut: { _ in 1 },
                finish: {}
            )
            if acknowledged || DispatchTime.now().uptimeNanoseconds >= deadlineNs {
                return
            }
            blockingRegion("moonlight.termAck")
            usleep(1000)
        }
    }

    func finalizeDisconnect(session: MoonlightControlSession) -> CheckedContinuation<Bool, Never>? {
        var lateHandshake: CheckedContinuation<Bool, Never>?
        _ = session.outbound.alone(
            change: { ring in
                session.flags.connected.set(false)
                session.atomics.sessionWord.store(0)
                if let disconnect = self.enet.disconnect() {
                    session.transport.send(disconnect)
                }
                self.enter(.closed, session: session)
                Self.discardAllOutbound(in: ring)
                self.publishStats(to: session)
                if let pending = self.handshake {
                    self.handshake = nil
                    lateHandshake = pending
                }
            },
            most: 0,
            takeOut: { _ in 1 },
            finish: {}
        )
        return lateHandshake
    }

    private func sendPeriodicPing(cipher: MoonlightControlCipher, transport: any MoonlightControlTransport) {
        withUnsafeTemporaryAllocation(byteCount: MoonlightProtocol.periodicPingLength, alignment: 4) { raw in
            let written = MoonlightInput.writePeriodicPing(into: raw)
            queueSingle(UnsafeRawBufferPointer(rebasing: raw[..<written]), cipher: cipher, transport: transport)
            flushOutgoing(transport: transport)
        }
    }

    private func queueSingle(
        _ plaintext: UnsafeRawBufferPointer,
        cipher: MoonlightControlCipher,
        transport: any MoonlightControlTransport
    ) {
        let seq = outboundSeq
        outboundSeq &+= 1
        let scratch = UnsafeMutableRawBufferPointer(start: sealScratch, count: Self.singleScratchBytes)
        guard let sealedLength = cipher.sealInto(seq, plaintext, scratch) else { return }
        let sealed = UnsafeRawBufferPointer(start: sealScratch, count: sealedLength)
        _ = enet.queueReliable(payload: sealed) { bytes in
            transport.send(bytes)
        }
    }

    private func queueReplugPair(
        _ slot: MoonlightOutboundSlot,
        cipher: MoonlightControlCipher,
        transport: any MoonlightControlTransport
    ) {
        let firstSeq = outboundSeq
        outboundSeq &+= 1
        let secondSeq = outboundSeq
        outboundSeq &+= 1
        let firstOut = UnsafeMutableRawBufferPointer(start: sealScratch, count: Self.singleScratchBytes)
        let secondBase = sealScratch.advanced(by: Self.singleScratchBytes)
        let secondOut = UnsafeMutableRawBufferPointer(start: secondBase, count: Self.singleScratchBytes)
        guard let firstLen = cipher.sealInto(firstSeq, slot.firstPayloadReadBuffer, firstOut),
              let secondLen = cipher.sealInto(secondSeq, slot.secondPayloadReadBuffer, secondOut) else { return }
        let firstSealed = UnsafeRawBufferPointer(start: sealScratch, count: firstLen)
        let secondSealed = UnsafeRawBufferPointer(start: secondBase, count: secondLen)
        _ = enet.queueReliablePair(first: firstSealed, second: secondSealed) { bytes in
            transport.send(bytes)
        }
    }
}
