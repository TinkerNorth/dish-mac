// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import Foundation

/// Up-direction streams encoding straight into the lock-free MPSC send ring.
extension SatelliteClient {

    func sendReport(controllerIndex: Int, report: GamepadReport) {
        let settled = settledProtocolVersion
        let payloadCount = ProtocolConstants.inputPayloadBytes(settledVersion: settled)
        sendEncrypted(msgType: ProtocolConstants.msgInput, payloadCount: payloadCount) { out in
            Encoders.writeInputPayload(
                controllerIndex: UInt8(truncatingIfNeeded: controllerIndex),
                report: report,
                settledVersion: settled,
                into: out
            )
        }
    }

    func sendMotion(controllerIndex: Int, sample: MotionSample, timestampDeltaUs: UInt32) {
        sendEncrypted(msgType: ProtocolConstants.msgMotion, payloadCount: ProtocolConstants.motionPayloadBytes) { out in
            Encoders.writeMotionPayload(
                controllerIndex: UInt8(truncatingIfNeeded: controllerIndex),
                sample: sample,
                timestampDeltaUs: timestampDeltaUs,
                into: out
            )
        }
    }

    func sendBattery(controllerIndex: Int, level: UInt8, status: BatteryStatus) {
        sendEncryptedDeferred(msgType: ProtocolConstants.msgBattery, payloadCount: ProtocolConstants.batteryPayloadBytes) { out in
            Encoders.writeBatteryPayload(
                controllerIndex: UInt8(truncatingIfNeeded: controllerIndex),
                level: level,
                status: status,
                into: out
            )
        }
    }

    func sendTouchpad(controllerIndex: Int, sample: TouchpadSample, eventTimeMs: UInt32, scrollV: Int16 = 0) {
        let index = UInt8(truncatingIfNeeded: controllerIndex)
        if ProtocolConstants.settledSpeaksV2(settledProtocolVersion) {
            sendEncrypted(msgType: ProtocolConstants.msgTouchpad, payloadCount: 1 + ProtocolConstants.pointerPayloadBytes) { out in
                Encoders.writePointerPayload(controllerIndex: index, sample: sample, eventTimeMs: eventTimeMs, scrollV: scrollV, into: out)
            }
        } else {
            sendEncrypted(msgType: ProtocolConstants.msgTouchpad, payloadCount: 1 + ProtocolConstants.touchpadPayloadBytes) { out in
                Encoders.writeTouchpadPayload(controllerIndex: index, sample: sample, eventTimeMs: eventTimeMs, into: out)
            }
        }
    }

    func sendSessionPointer(
        sample: TouchpadSample,
        eventTimeMs: UInt32,
        scrollV: Int16 = 0,
        scrollH: Int16 = 0,
        eventTimeUs: UInt32 = 0
    ) {
        let settled = settledProtocolVersion
        guard ProtocolConstants.settledSpeaksV5(settled) else { return }
        if ProtocolConstants.settledSpeaksV7(settled) {
            sendEncrypted(msgType: ProtocolConstants.msgPointer, payloadCount: ProtocolConstants.pointerPayloadBytesV7) { out in
                Protocol7Wire.writeSessionPointerV7(
                    sample: sample,
                    eventTimeMs: eventTimeMs,
                    scrollV: scrollV,
                    scrollH: scrollH,
                    eventTimeUs: eventTimeUs,
                    into: out
                )
            }
        } else {
            sendEncrypted(msgType: ProtocolConstants.msgPointer, payloadCount: ProtocolConstants.pointerPayloadBytes) { out in
                Encoders.writeSessionPointerPayload(sample: sample, eventTimeMs: eventTimeMs, scrollV: scrollV, into: out)
            }
        }
    }

    func sendKeyboard(_ packet: KeyboardPacket) {
        guard ProtocolConstants.settledSpeaksV7(settledProtocolVersion) else { return }
        sendEncrypted(msgType: ProtocolConstants.msgKeyboard, payloadCount: ProtocolConstants.keyboardPayloadBytes) { out in
            Protocol7Wire.writeKeyboard(packet, into: out)
        }
    }

    func sendTextInput(seq: UInt16, text: String) {
        guard ProtocolConstants.settledSpeaksV7(settledProtocolVersion),
              let encoded = Protocol7Wire.encodeText(seq: seq, text: text) else { return }
        sendEncrypted(msgType: ProtocolConstants.msgText, payloadCount: encoded.count) { out in
            encoded.copyBytes(to: out)
        }
    }

    func sendPointerAbs(_ packet: PointerAbsPacket) {
        guard ProtocolConstants.settledSpeaksV7(settledProtocolVersion) else { return }
        sendEncrypted(msgType: ProtocolConstants.msgPointerAbs, payloadCount: ProtocolConstants.pointerAbsPayloadBytes) { out in
            Protocol7Wire.writePointerAbs(packet, into: out)
        }
    }

    func sendPointerRel(_ packet: PointerRelPacket) {
        guard ProtocolConstants.settledSpeaksV7(settledProtocolVersion) else { return }
        sendEncrypted(msgType: ProtocolConstants.msgPointerRel, payloadCount: ProtocolConstants.pointerRelPayloadBytes) { out in
            Protocol7Wire.writePointerRel(packet, into: out)
        }
    }

    func sendClipboardEncoded(_ payload: Data) {
        guard ProtocolConstants.settledSpeaksV7(settledProtocolVersion), !payload.isEmpty else { return }
        sendEncrypted(msgType: ProtocolConstants.msgClipboard, payloadCount: payload.count) { out in
            payload.copyBytes(to: out)
        }
    }

    func sendSessionMode(_ packet: SessionModePacket) {
        guard ProtocolConstants.settledSpeaksV7(settledProtocolVersion) else { return }
        sendEncrypted(msgType: ProtocolConstants.msgSessionMode, payloadCount: ProtocolConstants.sessionModePayloadBytes) { out in
            Protocol7Wire.writeSessionMode(packet, into: out)
        }
    }

    func sendMicAudio(_ frame: AudioFrame) {
        sendEncrypted(msgType: ProtocolConstants.msgMicAudio, payloadCount: frame.payloadCount) { out in
            frame.writePayload(into: out)
        }
    }
}
