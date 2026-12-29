// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import CryptoKit
import Darwin
import DishCore
import Foundation

/// Encrypted protocol-1..8 UDP data-plane session to a single Satellite server:
/// lock-free MPSC outbound ring (`SatelliteSendQueue`) + dedicated receive loop,
/// 2 s heartbeat timer, replay guard, and ChaCha20-Poly1305 session AEAD.
final class SatelliteClient: @unchecked Sendable {

    static let heartbeatIntervalMs = ProtocolConstants.heartbeatIntervalMs
    static let heartbeatMissMax = ProtocolConstants.heartbeatMissMax

    let sendQueue: SatelliteSendQueue
    let sendDatagram: SocketSend
    let atomics = SatelliteClientAtomics()
    let queues = SatelliteClientQueues()
    let tally: WireTally
    let generationMail = Mailbox<SessionGeneration>()
    let latencyLock = TrackedLock(LatencyWindow(), "satellite.latency")
    let receiveBuffer = UnsafeMutableRawBufferPointer.allocate(
        byteCount: ProtocolConstants.udpDatagramMaxBytes,
        alignment: MemoryLayout<UInt64>.alignment
    )
    private let handlerLock = TrackedLock("satellite.handlers")
    private var handlerState = ReceiveHandlers()
    private let handlerMail = Mailbox<ReceiveHandlersBox>()

    private var boundHost = ""
    private var boundPort: UInt16 = 0
    var receiveGeneration = SessionGeneration.unkeyed
    var heartbeatTimer: DispatchSourceTimer?
    var receiveHandlers = ReceiveHandlers()

    var screenGrantActive: AtomicBool {
        atomics.screenGrantActive
    }

    var lastReadScreenEpochWord: AtomicWord {
        atomics.lastReadScreenEpochWord
    }

    var lastRecvCounter: AtomicCounter {
        atomics.lastRecvCounter
    }

    var heartbeatRunning: AtomicBool {
        atomics.heartbeatRunning
    }

    var ackRunning: AtomicBool {
        atomics.ackRunning
    }

    var missedAcks: AtomicInt {
        atomics.missedAcks
    }

    var connectionAlive: AtomicBool {
        atomics.connectionAlive
    }

    var sessionCloseReason: AtomicInt {
        atomics.sessionCloseReason
    }

    var pendingAckMs: AtomicWord {
        atomics.pendingAckMs
    }

    var heartbeatQueue: DispatchQueue {
        queues.heartbeatQueue
    }

    var ackQueue: DispatchQueue {
        queues.ackQueue
    }

    var ackQueueKey: DispatchSpecificKey<UInt8> {
        queues.ackQueueKey
    }

    var receiveDrained: DispatchGroup {
        queues.receiveDrained
    }

    var wakeReadFd: Int32 {
        queues.wakeReadFd
    }

    var wakeWriteFd: Int32 {
        queues.wakeWriteFd
    }

    init(
        sendQueueCapacity: Int = SatelliteSendQueue.defaultCapacity,
        sendDatagram: @escaping SocketSend = SatelliteClient.systemSend
    ) {
        self.sendDatagram = sendDatagram
        let wireTally = WireTally()
        tally = wireTally
        sendQueue = SatelliteSendQueue(
            capacity: sendQueueCapacity,
            sendCounterWord: atomics.sendCounterWord,
            tally: wireTally,
            sendDatagram: sendDatagram
        )
    }

    deinit {
        closeSocket()
        queues.closeWakePipe()
        atomics.deallocate()
        receiveBuffer.deallocate()
    }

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

    func nextSendMaterial() -> (key: SymmetricKey, token: UInt32, sequence: UInt64) {
        sendQueue.nextSendMaterial()
    }

    func flushSends() {
        sendQueue.flush()
    }

    // MARK: - Return-path callbacks

    var onRumble: ((RumbleCommand) -> Void)? {
        get { handlerLock.withLock { handlerState.rumble } }
        set { updateHandlers { $0.rumble = newValue } }
    }

    var onLightbar: ((LightbarCommand) -> Void)? {
        get { handlerLock.withLock { handlerState.lightbar } }
        set { updateHandlers { $0.lightbar = newValue } }
    }

    var onTriggerEffects: ((TriggerEffectsCommand) -> Void)? {
        get { handlerLock.withLock { handlerState.triggerEffects } }
        set { updateHandlers { $0.triggerEffects = newValue } }
    }

    var onPlayerLeds: ((PlayerLedsCommand) -> Void)? {
        get { handlerLock.withLock { handlerState.playerLeds } }
        set { updateHandlers { $0.playerLeds = newValue } }
    }

    var onSpeakerAudio: ((AudioFrame) -> Void)? {
        get { handlerLock.withLock { handlerState.speakerAudio } }
        set { updateHandlers { $0.speakerAudio = newValue } }
    }

    var onHapticAudio: ((AudioFrame) -> Void)? {
        get { handlerLock.withLock { handlerState.hapticAudio } }
        set { updateHandlers { $0.hapticAudio = newValue } }
    }

    var onMicLed: ((MicLedCommand) -> Void)? {
        get { handlerLock.withLock { handlerState.micLed } }
        set { updateHandlers { $0.micLed = newValue } }
    }

    var onPointerRefused: ((PointerRefusedCommand) -> Void)? {
        get { handlerLock.withLock { handlerState.pointerRefused } }
        set { updateHandlers { $0.pointerRefused = newValue } }
    }

    var onScreenState: ((ScreenStateNotice) -> Void)? {
        get { handlerLock.withLock { handlerState.screenState } }
        set { updateHandlers { $0.screenState = newValue } }
    }

    var onClipboard: ((ClipboardChunkPacket) -> Void)? {
        get { handlerLock.withLock { handlerState.clipboard } }
        set { updateHandlers { $0.clipboard = newValue } }
    }

    var onSessionMode: ((SessionModePacket) -> Void)? {
        get { handlerLock.withLock { handlerState.sessionMode } }
        set { updateHandlers { $0.sessionMode = newValue } }
    }

    var onSessionClose: ((CloseReason) -> Void)? {
        get { handlerLock.withLock { handlerState.sessionClose } }
        set { updateHandlers { $0.sessionClose = newValue } }
    }

    func setScreenHeartbeatState(granted: Bool, epoch: UInt32) {
        atomics.lastReadScreenEpochWord.store(Int64(epoch))
        atomics.screenGrantActive.set(granted)
    }

    func updateHandlers(_ change: (inout ReceiveHandlers) -> Void) {
        handlerLock.withLock {
            change(&handlerState)
            handlerMail.post(ReceiveHandlersBox(handlerState))
        }
    }

    func refreshReceiveHandlers() {
        if let fresh = handlerMail.take() {
            receiveHandlers = fresh.handlers
        }
    }

    // MARK: - Lifecycle & snapshots

    @discardableResult
    func setConnectionParams(
        host: String,
        udpPort: UInt16,
        token: UInt32,
        sessionKey: SymmetricKey,
        protocolVersion: Int = ProtocolConstants.protocolVersionWhenAbsent
    ) -> Bool {
        let fresh = SessionGeneration(key: sessionKey, token: token)
        guard installEndpointAndGeneration(host: host, udpPort: udpPort, generation: fresh) else { return false }
        atomics.protocolVersionWord.store(Int64(protocolVersion))
        atomics.screenGrantActive.set(false)
        atomics.lastReadScreenEpochWord.store(0)
        generationMail.post(fresh)
        atomics.lastRecvCounter.set(0)
        atomics.missedAcks.set(0)
        atomics.connectionAlive.set(true)
        atomics.heartbeatAckWord.store(0)
        atomics.sessionCloseReason.set(-1)
        latencyLock.withLock { window in
            atomics.pendingAckMs.store(0)
            window.reset()
        }
        return true
    }

    func closeSocket() {
        let retired = runLifecycleSync { () -> Int32 in
            stopHeartbeat()
            stopReceiveLoop()
            boundHost = ""
            boundPort = 0
            let senderFd = sendQueue.stopAndTakeFd()
            let wordFd = Int32(truncatingIfNeeded: atomics.fdWord.exchange(-1))
            return senderFd >= 0 ? senderFd : wordFd
        }
        if retired >= 0 {
            close(retired)
        }
    }

    var isOpen: Bool {
        atomics.fdWord.load() >= 0
    }

    var receiveFd: Int32 {
        Int32(truncatingIfNeeded: atomics.fdWord.load())
    }

    var sendCounter: UInt32 {
        UInt32(clamping: UInt64(bitPattern: atomics.sendCounterWord.load()))
    }

    var settledProtocolVersion: Int {
        Int(atomics.protocolVersionWord.loadRelaxed())
    }

    func heartbeatAckSnapshot() -> HeartbeatAck? {
        HeartbeatAck(packed: atomics.heartbeatAckWord.load())
    }

    func storeHeartbeatAck(_ ack: HeartbeatAck) {
        atomics.heartbeatAckWord.store(ack.packed)
    }

    func placeSendCounter(_ value: UInt64) {
        sendQueue.placeCounter(value)
    }

    private func runLifecycleSync<T>(_ body: () -> T) -> T {
        if DispatchQueue.getSpecific(key: queues.lifecycleQueueKey) != nil {
            return body()
        }
        return queues.lifecycleQueue.sync(execute: body)
    }

    private func installEndpointAndGeneration(host: String, udpPort: UInt16, generation fresh: SessionGeneration) -> Bool {
        runLifecycleSync {
            let open = atomics.fdWord.load() >= 0
            if open, host == boundHost, udpPort == boundPort {
                _ = sendQueue.configure(fd: nil, dest: nil, generation: fresh, resetCounter: true)
                return true
            }

            var addr = sockaddr_in()
            addr.sin_family = sa_family_t(AF_INET)
            addr.sin_port = udpPort.bigEndian
            guard inet_pton(AF_INET, host, &addr.sin_addr) == 1 else { return false }
            let fd = openSatelliteUdpSocket()
            guard fd >= 0 else { return false }
            if open {
                stopHeartbeat()
                stopReceiveLoop()
            }
            boundHost = host
            boundPort = udpPort
            let previousSenderFd = sendQueue.configure(fd: fd, dest: addr, generation: fresh, resetCounter: true)
            let previousWordFd = Int32(truncatingIfNeeded: atomics.fdWord.exchange(Int64(fd)))
            let stale = previousSenderFd >= 0 ? previousSenderFd : previousWordFd
            if stale >= 0 {
                close(stale)
            }
            return true
        }
    }
}
