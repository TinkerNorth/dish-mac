// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Darwin
import DishCore
import Foundation

/// Encrypt + sendto, the heartbeat timer and the receive loop. Factored out
/// of the main `SatelliteClient` class for readability only — all state lives
/// in the single session instance. Framing/AEAD are pure DishCore
/// (`PacketCodec` / `SessionCrypto`); this file is the socket shell.
extension SatelliteClient {

    // MARK: - Lock-free enqueue to dedicated sender thread

    /// Enqueue one inner frame directly into the lock-free MPSC send ring.
    /// The dedicated `.userInteractive` sender thread seals in place and
    /// issues the non-blocking `sendto` in strict monotonic counter order,
    /// with zero locks and zero heap allocations on the producer thread.
    func sendEncrypted(msgType: UInt16, payloadCount: Int, encode: (UnsafeMutableRawBufferPointer) -> Void) {
        guard isOpen, payloadCount >= 0 else { return }
        _ = sendQueue.enqueue(msgType: msgType, payloadCount: payloadCount, encode: encode)
    }

    // MARK: - Heartbeat (timer, no busy-wait — gap G19)

    /// Start the 2 s heartbeat timer (contract §Liveness). First beat fires
    /// immediately so a fresh session proves the data path without waiting a
    /// full interval.
    func startHeartbeat() {
        if heartbeatRunning.get() {
            return
        }
        heartbeatRunning.set(true)
        missedAcks.set(0)
        connectionAlive.set(true)
        let timer = DispatchSource.makeTimerSource(queue: heartbeatQueue)
        timer.schedule(
            deadline: .now(),
            repeating: .milliseconds(Self.heartbeatIntervalMs),
            leeway: .milliseconds(100)
        )
        timer.setEventHandler { [weak self] in self?.heartbeatTick() }
        heartbeatTimer = timer
        timer.resume()
    }

    func stopHeartbeat() {
        heartbeatRunning.set(false)
        heartbeatTimer?.cancel()
        heartbeatTimer = nil
    }

    private func heartbeatTick() {
        guard heartbeatRunning.get() else { return }
        if ProtocolConstants.settledSpeaksV6(settledProtocolVersion), screenGrantActive.get() {
            let epoch = UInt32(truncatingIfNeeded: lastReadScreenEpochWord.loadRelaxed())
            sendEncrypted(
                msgType: ProtocolConstants.msgHeartbeat,
                payloadCount: ProtocolConstants.heartbeatV6PayloadBytes
            ) { Encoders.writeHeartbeatPayload(screenEpoch: epoch, into: $0) }
        } else {
            sendEncrypted(msgType: ProtocolConstants.msgHeartbeat, payloadCount: 0) { _ in }
        }
        // The RTT clock starts on this session's own stamp. armPing keeps an
        // in-flight ping's clock (overwriting would pair a late ack with the
        // newer stamp and read artificially low) and reclaims past the 5 s
        // loss cap — the rule lives in DishCore.LatencyWindow (gap G13).
        armLatencyPing(nowMs: Self.monotonicNowMs())
        if missedAcks.incrementAndGet() >= Self.heartbeatMissMax {
            connectionAlive.set(false)
        }
    }

    // MARK: - Receive loop

    func startReceiveLoop() {
        if ackRunning.getAndSet(true) {
            return
        }
        drainWakePipe()
        let drained = receiveDrained
        drained.enter()
        ackQueue.async { [weak self] in
            defer { drained.leave() }
            while let self, ackRunning.get() {
                let keepGoing = autoreleasepool { receiveOne() }
                if !keepGoing {
                    break
                }
            }
        }
    }

    /// Stop the loop, wake `poll()` immediately via the self-pipe, and join it
    /// so the fd closes cleanly in sub-millisecond time without blocking
    /// `@MainActor` for 500 ms. Skips the group wait when invoked from inside
    /// `ackQueue` itself (e.g. `deinit` as the last reference drops on `ackQueue`),
    /// while always joining from external callers so concurrent `closeSocket()`
    /// calls never close `fd` while `poll()` is still active.
    func stopReceiveLoop() {
        if ackRunning.getAndSet(false) {
            signalWakePipe()
        }
        if DispatchQueue.getSpecific(key: ackQueueKey) == nil {
            blockingRegion("satellite.receiveJoin")
            _ = receiveDrained.wait(timeout: .now() + 1.0)
            drainWakePipe()
        }
    }

    private func signalWakePipe() {
        guard wakeWriteFd >= 0 else { return }
        var wake: UInt8 = 1
        _ = Darwin.write(wakeWriteFd, &wake, 1)
    }

    private func drainWakePipe() {
        guard wakeReadFd >= 0 else { return }
        var byte: UInt8 = 0
        while Darwin.read(wakeReadFd, &byte, 1) > 0 {}
    }

    private enum PollOutcome {
        case datagram
        case idle
        case stop
    }

    /// One datagram into the loop's own buffer, at the contract's ceiling:
    /// `recvfrom` truncates to the buffer, and a truncated audio ciphertext
    /// fails the AEAD, so a shorter buffer drops every full-size speaker
    /// frame in silence. Uses `poll()` with the wake pipe so `stopReceiveLoop`
    /// wakes immediately. Returns false when the loop should exit.
    private func receiveOne() -> Bool {
        let fd = receiveFd
        if fd < 0 {
            return false
        }
        blockingRegion("satellite.recvfrom")
        if wakeReadFd >= 0 {
            switch waitForDatagramOrWake(socketFd: fd) {
            case .datagram: break
            case .idle: return true
            case .stop: return false
            }
        }
        let buffer = receiveBuffer
        var from = sockaddr_in()
        var fl = socklen_t(MemoryLayout<sockaddr_in>.size)
        let flags: Int32 = wakeReadFd >= 0 ? MSG_DONTWAIT : 0
        let bytesRead = withUnsafeMutablePointer(to: &from) { fp in
            fp.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                Darwin.recvfrom(fd, buffer.baseAddress, buffer.count, flags, sa, &fl)
            }
        }
        guard bytesRead > 0 else { return true }
        processIncoming(UnsafeRawBufferPointer(rebasing: buffer[..<bytesRead]))
        return true
    }

    private func waitForDatagramOrWake(socketFd: Int32) -> PollOutcome {
        var pfds = (
            pollfd(fd: socketFd, events: Int16(POLLIN), revents: 0),
            pollfd(fd: wakeReadFd, events: Int16(POLLIN), revents: 0)
        )
        let ready = withUnsafeMutablePointer(to: &pfds) { pointer in
            pointer.withMemoryRebound(to: pollfd.self, capacity: 2) { Darwin.poll($0, 2, 500) }
        }
        if ready < 0 {
            return errno == EINTR ? .idle : .stop
        }
        guard ready > 0 else { return .idle }
        let fatalMask = Int16(POLLNVAL | POLLHUP)
        if pfds.1.revents & (fatalMask | Int16(POLLERR)) != 0 {
            return .stop
        }
        if pfds.1.revents & Int16(POLLIN) != 0 {
            drainWakePipe()
            return ackRunning.get() ? .idle : .stop
        }
        guard ackRunning.get() else { return .stop }
        if pfds.0.revents & fatalMask != 0 {
            return .stop
        }
        if pfds.0.revents & Int16(POLLERR) != 0 {
            var socketError: Int32 = 0
            var length = socklen_t(MemoryLayout<Int32>.size)
            _ = getsockopt(socketFd, SOL_SOCKET, SO_ERROR, &socketError, &length)
            if pfds.0.revents & Int16(POLLIN) == 0 {
                return .idle
            }
        }
        return pfds.0.revents & Int16(POLLIN) != 0 ? .datagram : .idle
    }

    /// One whole datagram handed in as `Data`, as the tests hand them.
    func processIncoming(_ datagram: Data) {
        datagram.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in processIncoming(raw) }
    }

    /// One datagram where it lies: header read in place → token filter →
    /// replay guard (G3) → AEAD open of the box in place, bound to
    /// direction/counter/token (G1/G2) → inner dispatch on a slice of the
    /// plaintext. Every failure is a silent drop, like the sibling clients.
    func processIncoming(_ datagram: UnsafeRawBufferPointer) {
        guard let header = PacketCodec.parseHeader(datagram) else { return }
        if let fresh = generationMail.take() {
            receiveGeneration = fresh
            lastRecvCounter.set(0)
        }
        let session = receiveGeneration
        guard header.token == session.token else { return }

        // Replay guard (server→client): drop counter <= last DECRYPTED
        // counter; first packet exempt while the guard is 0. The guard only
        // advances after a successful open, so a forged header can't wedge
        // the stream (mirrors satellite_jni receiveAck).
        let lastRecv = UInt32(truncatingIfNeeded: lastRecvCounter.current())
        if lastRecv != 0, header.counter <= lastRecv {
            return
        }

        guard let plain = try? SessionCrypto.open(
            boxBytes: UnsafeRawBufferPointer(rebasing: datagram[ProtocolConstants.headerSize...]),
            key: session.key,
            direction: .down,
            counter: header.counter,
            token: session.token
        ) else { return }
        lastRecvCounter.set(UInt64(header.counter))

        guard let inner = PacketCodec.parseInnerInPlace(plain) else { return }
        dispatch(inner)
    }

    /// Route one decrypted inner message. Runs on the receive queue; handlers
    /// hop threads themselves if they need to.
    private func dispatch(_ inner: PacketCodec.InnerMessage) {
        refreshReceiveHandlers()
        tally.received(inner.msgType)
        switch inner.msgType {
        case ProtocolConstants.msgHeartbeatAck:
            // Pair the ack with the in-flight ping BEFORE the liveness flags
            // flip, so the RTT window and the alive tick agree on ordering.
            recordLatencyAck(nowMs: Self.monotonicNowMs())
            missedAcks.set(0)
            connectionAlive.set(true)
            // Enriched ack (backend/count/epoch/bitmap) → snapshot for the
            // reconcile poll. A short (pre-protocol-1) ack still counts for
            // liveness above, just not for reconcile (gap G9 parse side).
            if let ack = HeartbeatAck.parse(inner.payload) {
                storeHeartbeatAck(ack)
            }
        case ProtocolConstants.msgRumble:
            guard let rumble = RumbleCommand.parse(inner.payload) else { return }
            receiveHandlers.rumble?(rumble)
        case ProtocolConstants.msgLightbar:
            guard let lightbar = LightbarCommand.parse(inner.payload) else { return }
            receiveHandlers.lightbar?(lightbar)
        case ProtocolConstants.msgTriggerEffects:
            guard let effects = TriggerEffectsCommand.parse(inner.payload) else { return }
            receiveHandlers.triggerEffects?(effects)
        case ProtocolConstants.msgPlayerLeds:
            guard let leds = PlayerLedsCommand.parse(inner.payload) else { return }
            receiveHandlers.playerLeds?(leds)
        case ProtocolConstants.msgSpeakerAudio:
            guard let frame = AudioFrame.parse(inner.payload) else { return }
            receiveHandlers.speakerAudio?(frame)
        case ProtocolConstants.msgHapticAudio:
            guard let frame = AudioFrame.parse(inner.payload) else { return }
            receiveHandlers.hapticAudio?(frame)
        case ProtocolConstants.msgMicLed:
            guard let led = MicLedCommand.parse(inner.payload) else { return }
            receiveHandlers.micLed?(led)
        default:
            dispatchControlNotice(inner)
        }
    }

    private func dispatchControlNotice(_ inner: PacketCodec.InnerMessage) {
        switch inner.msgType {
        case ProtocolConstants.msgPointerRefused:
            guard let refused = PointerRefusedCommand.parse(inner.payload) else { return }
            receiveHandlers.pointerRefused?(refused)
        case ProtocolConstants.msgScreenState:
            guard let notice = ScreenStateNotice.parse(inner.payload) else { return }
            receiveHandlers.screenState?(notice)
        case ProtocolConstants.msgClipboard:
            guard let chunk = Protocol7Wire.parseClipboardChunk(inner.payload) else { return }
            receiveHandlers.clipboard?(chunk)
        case ProtocolConstants.msgSessionMode:
            guard let mode = Protocol7Wire.parseSessionMode(inner.payload) else { return }
            receiveHandlers.sessionMode?(mode)
        case ProtocolConstants.msgSessionClose:
            guard let byte = inner.payload.first else { return }
            // Latch the reason and mark dead NOW: the session is already gone
            // server-side, so the alive tick doesn't wait out the full
            // heartbeat death window (gap G10 parse side). Unknown FUTURE
            // reason bytes degrade to the transient default arm.
            sessionCloseReason.set(Int(byte))
            connectionAlive.set(false)
            receiveHandlers.sessionClose?(CloseReason(rawValue: byte) ?? .shutdown)
        default:
            break
        }
    }
}
