// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Darwin
import DishCore
import Foundation

/// Direct calling-thread outbound send, deferred cold-path send, 2 s heartbeat
/// timer, and dedicated UDP receive loop.
extension SatelliteClient {

    func sendEncrypted(msgType: UInt16, payloadCount: Int, encode: (UnsafeMutableRawBufferPointer) -> Void) {
        guard isOpen, payloadCount >= 0 else { return }
        _ = sender.send(
            session: sender.currentSession,
            msgType: msgType,
            payloadCount: payloadCount,
            encode: encode
        )
    }

    func sendEncryptedDeferred(msgType: UInt16, payloadCount: Int, encode: (UnsafeMutableRawBufferPointer) -> Void) {
        guard isOpen, payloadCount >= 0 else { return }
        _ = sender.sendDeferred(
            session: sender.currentSession,
            msgType: msgType,
            payloadCount: payloadCount,
            encode: encode
        )
    }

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

    func heartbeatTick() {
        guard heartbeatRunning.get() else { return }
        // X-20: stamp the ping clock and count the in-flight beat before the
        // datagram leaves so an instant loopback/LAN ack pairs cleanly.
        armLatencyPing(nowMs: Self.monotonicNowMs())
        if missedAcks.incrementAndGet() >= Self.heartbeatMissMax {
            connectionAlive.set(false)
        }
        // N3: defer cold heartbeat pings to the overflow sender thread so
        // heartbeat traffic never holds the turn ahead of input threads.
        if ProtocolConstants.settledSpeaksV6(settledProtocolVersion), atomics.screenGrantActive.get() {
            let epoch = UInt32(truncatingIfNeeded: atomics.lastReadScreenEpochWord.loadRelaxed())
            sendEncryptedDeferred(
                msgType: ProtocolConstants.msgHeartbeat,
                payloadCount: ProtocolConstants.heartbeatV6PayloadBytes
            ) { Encoders.writeHeartbeatPayload(screenEpoch: epoch, into: $0) }
        } else {
            sendEncryptedDeferred(msgType: ProtocolConstants.msgHeartbeat, payloadCount: 0) { _ in }
        }
    }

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

    func stopReceiveLoop() {
        if ackRunning.getAndSet(false) {
            signalWakePipe()
        }
        if DispatchQueue.getSpecific(key: queues.ackQueueKey) == nil {
            blockingRegion("satellite.receiveJoin")
            _ = receiveDrained.wait(timeout: .now() + 1.0)
            drainWakePipe()
        }
    }

    private func signalWakePipe() {
        guard queues.wakeWriteFd >= 0 else { return }
        var wake: UInt8 = 1
        _ = Darwin.write(queues.wakeWriteFd, &wake, 1)
    }

    private func drainWakePipe() {
        guard queues.wakeReadFd >= 0 else { return }
        var byte: UInt8 = 0
        while Darwin.read(queues.wakeReadFd, &byte, 1) > 0 {}
    }

    private enum PollOutcome {
        case datagram
        case idle
        case stop
    }

    private func receiveOne() -> Bool {
        let fd = receiveFd
        guard fd >= 0 else { return false }
        blockingRegion("satellite.recvfrom")
        if queues.wakeReadFd >= 0 {
            switch waitForDatagramOrWake(socketFd: fd) {
            case .datagram: break
            case .idle: return true
            case .stop: return false
            }
        }
        let buffer = receiveBuffer
        var from = sockaddr_in()
        var fl = socklen_t(MemoryLayout<sockaddr_in>.size)
        let flags: Int32 = queues.wakeReadFd >= 0 ? MSG_DONTWAIT : 0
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
            pollfd(fd: queues.wakeReadFd, events: Int16(POLLIN), revents: 0)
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

    func processIncoming(_ datagram: Data) {
        datagram.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in processIncoming(raw) }
    }

    func processIncoming(_ datagram: UnsafeRawBufferPointer) {
        guard let header = PacketCodec.parseHeader(datagram) else { return }
        if let fresh = generationMail.take() {
            receiveGeneration = fresh
            atomics.lastRecvCounter.set(0)
        }
        let session = receiveGeneration
        guard header.token == session.token else { return }
        let lastRecv = UInt32(truncatingIfNeeded: atomics.lastRecvCounter.current())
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
        atomics.lastRecvCounter.set(UInt64(header.counter))
        guard let inner = PacketCodec.parseInnerInPlace(plain) else { return }
        dispatch(inner)
    }

    private func dispatch(_ inner: PacketCodec.InnerMessage) {
        refreshReceiveHandlers()
        tally.received(inner.msgType)
        switch inner.msgType {
        case ProtocolConstants.msgHeartbeatAck:
            recordLatencyAck(nowMs: Self.monotonicNowMs())
            missedAcks.set(0)
            connectionAlive.set(true)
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
            sessionCloseReason.set(Int(byte))
            connectionAlive.set(false)
            receiveHandlers.sessionClose?(CloseReason(rawValue: byte) ?? .shutdown)
        default:
            break
        }
    }
}
