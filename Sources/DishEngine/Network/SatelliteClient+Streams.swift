// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import Foundation

/// The up-direction streams: each one encodes its payload straight into the
/// send's stack buffer through `sendEncrypted`, so no stream builds a `Data`.
extension SatelliteClient {

    // MARK: - Input (hot path)

    /// One `sendto` per report, on the caller's thread, no buffering, in the
    /// shape the SETTLED version decodes: 17 bytes with the extended-buttons
    /// word on version 4 and later, 13 before.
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

    // MARK: - Motion (IMU)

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

    // MARK: - Battery

    /// Forward a battery snapshot (MSG_BATTERY 0x000B). `level` is 0...100,
    /// or `ProtocolConstants.batteryLevelUnknown` (0xFF) for status-only
    /// readers; senders with no battery information at all MUST NOT call.
    /// The main actor sends it too, through the same gate as the pads.
    func sendBattery(controllerIndex: Int, level: UInt8, status: BatteryStatus) {
        sendEncrypted(msgType: ProtocolConstants.msgBattery, payloadCount: ProtocolConstants.batteryPayloadBytes) { out in
            Encoders.writeBatteryPayload(
                controllerIndex: UInt8(truncatingIfNeeded: controllerIndex),
                level: level,
                status: status,
                into: out
            )
        }
    }

    // MARK: - Touchpad

    /// Forward a touchpad sample (MSG_TOUCHPAD 0x000C) in the shape the
    /// SETTLED version decodes: the 19-byte POINTER frame on version 2 and
    /// later, the 16-byte frame on version 1, which drops anything longer.
    /// Coordinates are normalised int16; the caller scales. Hot path:
    /// GameController touchpad callback thread.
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

    /// Forward a session-scoped pointer sample (MSG_POINTER 0x0016, protocol 5+;
    /// 24-byte v7 extension with `scrollH` + `eventTimeUs` when settled >= 7).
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

    // MARK: - Protocol 7 Desktop / Game input & sync (`0x0019`–`0x0020`)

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

    // MARK: - Microphone

    /// One 20 ms Opus packet from the pad's microphone (MSG_MIC_AUDIO 0x0012).
    /// The caller enforces mute: a muted client calls this not at all.
    func sendMicAudio(_ frame: AudioFrame) {
        sendEncrypted(msgType: ProtocolConstants.msgMicAudio, payloadCount: frame.payloadCount) { out in
            frame.writePayload(into: out)
        }
    }
}
