// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Darwin
import DishCore
import Foundation

/// RX/overflow service loop and outside-turn callback dispatch for `MoonlightControlSession`.
extension MoonlightControlSession {

    func runEnetLoop() {
        var keepRunning = true
        while keepRunning {
            autoreleasepool {
                drainWakePipe()
                var step = MoonlightLoopStep()
                let outboundDrained = outbound.alone(
                    change: { ring in self.serviceUnderTurn(ring: ring, step: &step) },
                    most: Self.maxPerCall,
                    takeOut: { slot in self.proto.encodeSealAndQueue(slot, session: self, allowStopping: false) },
                    finish: { self.proto.flushOutgoing(transport: self.transport) }
                )
                dispatchOutsideTurn(step)
                if flags.stopRequested.get() || !flags.running.get() {
                    keepRunning = false
                } else if outboundDrained, !step.moreRxWork, !rxRing.hasPending, outbound.ring.isEmpty() {
                    waitForWork(pollMs: step.isConnecting ? 25 : 100)
                }
            }
        }
        drainRemainingOnExit()
    }

    func wipeSensitiveState() {
        flags.hasKey.set(false)
        var clearHook: (@Sendable () -> Void)?
        _ = outbound.alone(
            change: { ring in clearHook = self.proto.wipeAll(ring: ring) },
            most: 0,
            takeOut: { _ in 1 },
            finish: {}
        )
        inboundCipherBox.store(nil)
        clearHook?()
    }

    func dispatchOutsideTurn(_ step: MoonlightLoopStep) {
        if let settled = step.settledHandshake {
            settled.0.resume(returning: settled.1 && !flags.stopRequested.get())
        }
        if step.justConnected, !flags.stopRequested.get(), let onLinkChanged {
            let stopFlag = flags.stopRequested
            eventQueue.async {
                guard !stopFlag.get() else { return }
                onLinkChanged(true)
            }
        }
        if !step.receivedPayloads.isEmpty, !flags.stopRequested.get() {
            let payloads = step.receivedPayloads
            let cipherBox = inboundCipherBox
            let onEvent = onEvent
            let stopFlag = flags.stopRequested
            eventQueue.async {
                guard !stopFlag.get() else { return }
                for payload in payloads {
                    guard !stopFlag.get() else { return }
                    let opened = cipherBox.withValue { $0?.cipher.open(payload) }
                    if case let .plaintext(plaintext) = opened, let event = decodeMoonlightEvent(plaintext) {
                        onEvent(event)
                    }
                }
            }
        }
        if step.lostLink, !flags.stopRequested.get() {
            let onClosed = onClosed
            let onLinkChanged = onLinkChanged
            let stopFlag = flags.stopRequested
            eventQueue.async {
                guard !stopFlag.get() else { return }
                onLinkChanged?(false)
                onClosed()
            }
        }
    }

    func wakeLoop() {
        guard wakeWriteFd >= 0 else { return }
        var byte: UInt8 = 1
        while Darwin.write(wakeWriteFd, &byte, 1) < 0 {
            if errno == EINTR {
                continue
            }
            break
        }
    }

    func drainWakePipe() {
        guard wakeReadFd >= 0 else { return }
        withUnsafeTemporaryAllocation(byteCount: 64, alignment: 1) { scratch in
            guard let base = scratch.baseAddress else { return }
            while true {
                let count = Darwin.read(wakeReadFd, base, 64)
                if count > 0 {
                    continue
                }
                if count < 0, errno == EINTR {
                    continue
                }
                break
            }
        }
    }

    private func serviceUnderTurn(ring: MoonlightOutboundRing, step: inout MoonlightLoopStep) {
        guard flags.running.get(), !flags.stopRequested.get() else { return }
        var processedRx = 0
        while processedRx < Self.maxRxPerStep, let box = rxRing.dequeue() {
            processedRx += 1
            proto.processInbound(box.datagram, ring: ring, session: self, step: &step)
        }
        if rxRing.hasPending {
            step.moreRxWork = true
        }
        proto.checkHandshakeProgress(session: self, step: &step)
        step.isConnecting = proto.handshake != nil
        proto.publishStats(to: self)
    }

    private func waitForWork(pollMs: Int32) {
        guard wakeReadFd >= 0, !flags.stopRequested.get(), flags.running.get() else { return }
        var pfd = pollfd(fd: wakeReadFd, events: Int16(POLLIN), revents: 0)
        blockingRegion("moonlight.enetWait")
        _ = Darwin.poll(&pfd, 1, pollMs)
    }

    private func drainRemainingOnExit() {
        var pendingHandshake: CheckedContinuation<Bool, Never>?
        _ = outbound.alone(
            change: { _ in
                self.proto.publishStats(to: self)
                if let handshake = self.proto.handshake {
                    self.proto.handshake = nil
                    pendingHandshake = handshake
                }
            },
            most: 0,
            takeOut: { _ in 1 },
            finish: {}
        )
        pendingHandshake?.resume(returning: false)
    }
}
