// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import Foundation

/// Hot direct and cold deferred outbound send entry points for `MoonlightControlSession`.
extension MoonlightControlSession {

    // MARK: - Hot direct sends (calling thread takes turn; wakes RX only on overflow)

    func sendControllerState(_ frame: MoonlightInput.PadFrame) {
        enqueueDirect { slot in
            slot.firstLength = UInt8(MoonlightInput.writeControllerMulti(frame, into: slot.firstPayloadBuffer))
        }
    }

    func sendControllerTouch(controller: UInt8, emission: MoonlightTouchEmission) {
        enqueueDirect { slot in
            slot.firstLength = UInt8(MoonlightInput.writeControllerTouch(
                controller: controller,
                event: emission.event,
                pointerId: emission.pointerId,
                x: emission.x,
                y: emission.y,
                pressure: emission.pressure,
                into: slot.firstPayloadBuffer
            ))
        }
    }

    func sendControllerMotion(controller: UInt8, type: UInt8, x: Float, y: Float, z: Float) {
        enqueueDirect { slot in
            slot.firstLength = UInt8(MoonlightInput.writeControllerMotion(
                controller: controller,
                type: type,
                x: x,
                y: y,
                z: z,
                into: slot.firstPayloadBuffer
            ))
        }
    }

    func sendMouseMoveRel(deltaX: Int16, deltaY: Int16) {
        enqueueDirect { slot in
            slot.firstLength = UInt8(MoonlightInput.writeMouseMoveRel(deltaX: deltaX, deltaY: deltaY, into: slot.firstPayloadBuffer))
        }
    }

    func sendMouseMoveAbs(x: Int16, y: Int16, referenceWidth: Int16, referenceHeight: Int16) {
        enqueueDirect { slot in
            slot.firstLength = UInt8(MoonlightInput.writeMouseMoveAbs(
                x: x,
                y: y,
                referenceWidth: referenceWidth,
                referenceHeight: referenceHeight,
                into: slot.firstPayloadBuffer
            ))
        }
    }

    func sendMouseButton(down: Bool, button: UInt8) {
        enqueueDirect { slot in
            slot.firstLength = UInt8(MoonlightInput.writeMouseButton(down: down, button: button, into: slot.firstPayloadBuffer))
        }
    }

    func sendMouseScroll(amount: Int16) {
        enqueueDirect { slot in
            slot.firstLength = UInt8(MoonlightInput.writeMouseScroll(amount: amount, into: slot.firstPayloadBuffer))
        }
    }

    func sendMouseHScroll(amount: Int16) {
        enqueueDirect { slot in
            slot.firstLength = UInt8(MoonlightInput.writeMouseHScroll(amount: amount, into: slot.firstPayloadBuffer))
        }
    }

    func sendKeyboard(down: Bool, keyCode: UInt16, modifiers: UInt8, flags: UInt8 = 0) {
        enqueueDirect { slot in
            slot.firstLength = UInt8(MoonlightInput.writeKeyboard(
                down: down,
                keyCode: keyCode,
                modifiers: modifiers,
                flags: flags,
                into: slot.firstPayloadBuffer
            ))
        }
    }

    func sendUtf8Text(_ text: String) {
        enqueueDirect { slot in
            slot.firstLength = UInt8(MoonlightInput.writeUtf8Text(text, into: slot.firstPayloadBuffer))
        }
    }

    /// Raw control plaintext send: hot input (`0x0206`) sends directly; cold
    /// video control (`0x0301`, `0x0302`, `0x5502`) routes deferred.
    func sendControlPlaintext(_ plaintext: Data) {
        guard plaintext.count >= MoonlightProtocol.controlHeaderLength,
              plaintext.count <= MoonlightOutboundSlot.maxPayloadBytes else { return }
        if Self.isColdControlPacket(plaintext) {
            sendControlPlaintextDeferred(plaintext)
        } else {
            enqueueDirect { slot in
                _ = plaintext.copyBytes(to: slot.firstPayloadBuffer)
                slot.firstLength = UInt8(plaintext.count)
            }
        }
    }

    // MARK: - Cold / low-QoS deferred sends (never hold `taken` on calling thread)

    func sendControllerArrival(_ arrival: MoonlightInput.PadArrival) {
        enqueueDeferred { slot in
            slot.firstLength = UInt8(MoonlightInput.writeControllerArrival(arrival, into: slot.firstPayloadBuffer))
        }
    }

    func sendControllerReplug(number: UInt8, otherPadsMask: UInt16, arrival: MoonlightInput.PadArrival) {
        let unplug = MoonlightInput.PadFrame(controller: number, activeMask: otherPadsMask)
        enqueueDeferred(kind: MoonlightOutboundSlot.kindReplugPair) { slot in
            slot.firstLength = UInt8(MoonlightInput.writeControllerMulti(unplug, into: slot.firstPayloadBuffer))
            slot.secondLength = UInt8(MoonlightInput.writeControllerArrival(arrival, into: slot.secondPayloadBuffer))
        }
    }

    func sendControllerBattery(controller: UInt8, state: UInt8, percentage: UInt8) {
        enqueueDeferred { slot in
            slot.firstLength = UInt8(MoonlightInput.writeControllerBattery(
                controller: controller,
                state: state,
                percentage: percentage,
                into: slot.firstPayloadBuffer
            ))
        }
    }

    func sendRequestIdr() {
        enqueueDeferred { slot in
            slot.firstLength = UInt8(MoonlightInput.writeRequestIdr(into: slot.firstPayloadBuffer))
        }
    }

    func sendInvalidateReferenceFrames(firstFrame: UInt64, lastFrame: UInt64) {
        enqueueDeferred { slot in
            slot.firstLength = UInt8(MoonlightInput.writeInvalidateReferenceFrames(
                firstFrame: firstFrame,
                lastFrame: lastFrame,
                into: slot.firstPayloadBuffer
            ))
        }
    }

    func sendFrameFecStatus(_ status: MoonlightInput.FrameFecStatus) {
        enqueueDeferred { slot in
            slot.firstLength = UInt8(MoonlightInput.writeFrameFecStatus(status, into: slot.firstPayloadBuffer))
        }
    }

    func sendControlPlaintextDeferred(_ plaintext: Data) {
        guard plaintext.count >= MoonlightProtocol.controlHeaderLength,
              plaintext.count <= MoonlightOutboundSlot.maxPayloadBytes else { return }
        enqueueDeferred { slot in
            _ = plaintext.copyBytes(to: slot.firstPayloadBuffer)
            slot.firstLength = UInt8(plaintext.count)
        }
    }

    @discardableResult
    func enqueueDirect(_ fill: (MoonlightOutboundSlot) -> Void) -> Bool {
        let session = currentSession
        guard session != 0, flags.connected.get(), !flags.stopRequested.get(), flags.hasKey.get() else {
            return false
        }
        let queued = outbound.leave { slot in
            slot.session = session
            slot.kind = MoonlightOutboundSlot.kindSingle
            slot.secondLength = 0
            fill(slot)
        }
        guard queued else { return false }
        let finished = outbound.takeTurn(
            most: Self.maxPerCall,
            takeOut: { slot in self.proto.encodeSealAndQueue(slot, session: self, allowStopping: false) },
            finish: { self.proto.flushOutgoing(transport: self.transport) }
        )
        if !finished {
            atomics.overflowWakeupsWord.fetchAddRelaxed(1)
            wakeLoop()
        }
        return true
    }

    @discardableResult
    func enqueueDeferred(kind: UInt8 = MoonlightOutboundSlot.kindSingle, _ fill: (MoonlightOutboundSlot) -> Void) -> Bool {
        let session = currentSession
        guard session != 0, flags.connected.get(), !flags.stopRequested.get(), flags.hasKey.get() else {
            return false
        }
        let queued = outbound.leave { slot in
            slot.session = session
            slot.kind = kind
            slot.secondLength = 0
            fill(slot)
        }
        guard queued else { return false }
        wakeLoop()
        return true
    }

    private static func isColdControlPacket(_ plaintext: Data) -> Bool {
        let type = UInt16(plaintext[plaintext.startIndex]) | (UInt16(plaintext[plaintext.index(after: plaintext.startIndex)]) << 8)
        return type == MoonlightProtocol.packetRequestIdr
            || type == MoonlightProtocol.packetRefFrameInvalidation
            || type == MoonlightProtocol.packetFrameFecStatus
    }
}
