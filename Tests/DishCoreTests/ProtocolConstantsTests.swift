// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.
//
// Pins the protocol-1 constants to the authoritative values in
// satellite/src/core/types.h (contract §UDP messages, §Liveness, §Crypto).
// The deleted topology opcodes 0x0004–0x0008 / 0x000E have NO constant — a
// stray reference fails to compile, which is the point.

import DishCore
import XCTest

final class ProtocolConstantsTests: XCTestCase {

    func testTheClientOffersEightAndStillSpeaksOne() {
        XCTAssertEqual(ProtocolConstants.protocolVersion, 8)
        XCTAssertEqual(ProtocolConstants.protocolVersionMin, 1)
        XCTAssertFalse(ProtocolConstants.settledSpeaksV8(7))
        XCTAssertTrue(ProtocolConstants.settledSpeaksV8(8))
    }

    func testAnAbsentVersionFieldReadsAsTheFirstVersion() {
        XCTAssertEqual(ProtocolConstants.protocolVersionWhenAbsent, 1)
        XCTAssertEqual(ProtocolConstants.catalogVersionWhenAbsent, 1)
    }

    func testOnlyASessionSettledOnTwoOrLaterSpeaksTheV2Frames() {
        XCTAssertFalse(ProtocolConstants.settledSpeaksV2(1))
        XCTAssertTrue(ProtocolConstants.settledSpeaksV2(2))
        XCTAssertTrue(ProtocolConstants.settledSpeaksV2(3))
    }

    func testOnlyASessionSettledOnFourOrLaterCarriesTheExtendedButtonsWord() {
        for version in 1 ... 3 {
            XCTAssertFalse(ProtocolConstants.settledSpeaksV4(version), "protocol \(version)")
            XCTAssertEqual(ProtocolConstants.inputPayloadBytes(settledVersion: version), 13, "protocol \(version)")
        }
        XCTAssertTrue(ProtocolConstants.settledSpeaksV4(4))
        XCTAssertTrue(ProtocolConstants.settledSpeaksV4(5))
        XCTAssertEqual(ProtocolConstants.inputPayloadBytes(settledVersion: 4), 17)
        XCTAssertEqual(ProtocolConstants.inputPayloadBytes(settledVersion: 5), 17)
    }

    func testOnlyASessionSettledOnFiveOrLaterSpeaksV5() {
        for version in 1 ... 4 {
            XCTAssertFalse(ProtocolConstants.settledSpeaksV5(version), "protocol \(version)")
        }
        XCTAssertTrue(ProtocolConstants.settledSpeaksV5(5))
        XCTAssertTrue(ProtocolConstants.settledSpeaksV5(6))
    }

    func testOnlyASessionSettledOnSixOrLaterSpeaksV6() {
        for version in 1 ... 5 {
            XCTAssertFalse(ProtocolConstants.settledSpeaksV6(version), "protocol \(version)")
        }
        XCTAssertTrue(ProtocolConstants.settledSpeaksV6(6))
        XCTAssertTrue(ProtocolConstants.settledSpeaksV6(7))
    }

    func testScreenHeartbeatAndScreenStateNoticeWireShapesMatchV6Contract() {
        let heartbeat = Encoders.heartbeatPayload(screenEpoch: 0x0102_0304)
        XCTAssertEqual(heartbeat, Data([0x01, 0x02, 0x03, 0x04]))
        XCTAssertNil(ScreenStateNotice.parse(Data([0x01, 0x02, 0x03])))
        XCTAssertEqual(
            ScreenStateNotice.parse(Data([0x00, 0x00, 0x00, 0x29])),
            ScreenStateNotice(screenEpoch: 41)
        )
    }

    func testSessionPointerAndPointerRefusedWireShapesMatchV5Contract() {
        let sample = TouchpadSample(
            finger0: TouchpadFinger(active: true, id: 3, x: 1000, y: -500),
            finger1: .none,
            buttonPressed: true
        )
        let payload = Encoders.sessionPointerPayload(sample: sample, eventTimeMs: 0x0102_0304, scrollV: 120)
        XCTAssertEqual(payload.count, 18, "MSG_POINTER carries 18-byte TouchpadReportV2 with NO ctrlIdx")
        let perCtrl = Encoders.pointerPayload(controllerIndex: 7, sample: sample, eventTimeMs: 0x0102_0304, scrollV: 120)
        XCTAssertEqual(payload, Data(perCtrl.dropFirst()), "bytes 0..17 equal pointerPayload bytes 1..18")

        XCTAssertNil(PointerRefusedCommand.parse(Data()))
        XCTAssertEqual(PointerRefusedCommand.parse(Data([0])), PointerRefusedCommand(refused: false))
        XCTAssertEqual(PointerRefusedCommand.parse(Data([1])), PointerRefusedCommand(refused: true))

        let ack = HeartbeatAck(backendAvailable: true, activeCount: 5, epoch: 1, bitmap: 0b0000_0000_0000_0101)
        XCTAssertEqual(ack.otherSlots, 3, "5 total active minus 2 local bits = 3 elsewhere")
        let clamped = HeartbeatAck(backendAvailable: true, activeCount: 1, epoch: 1, bitmap: 0b0000_0000_0000_0111)
        XCTAssertEqual(clamped.otherSlots, 0)
    }

    func testTheExtendedButtonBitsAreTheContractTableInSdlsNames() {
        XCTAssertEqual(ProtocolConstants.extButtonRightPaddle1, 0x0001)
        XCTAssertEqual(ProtocolConstants.extButtonLeftPaddle1, 0x0002)
        XCTAssertEqual(ProtocolConstants.extButtonRightPaddle2, 0x0004)
        XCTAssertEqual(ProtocolConstants.extButtonLeftPaddle2, 0x0008)
        XCTAssertEqual(ProtocolConstants.extButtonMisc1, 0x0010)
        XCTAssertEqual(ProtocolConstants.extButtonLeftPadClick, 0x0020)
        XCTAssertEqual(ProtocolConstants.extButtonRightPadClick, 0x0040)
        XCTAssertEqual(ProtocolConstants.extButtonLeftTriggerClick, 0x0080)
        XCTAssertEqual(ProtocolConstants.extButtonRightTriggerClick, 0x0100)
        XCTAssertEqual(ProtocolConstants.extButtonLeftStickTouch, 0x0200)
        XCTAssertEqual(ProtocolConstants.extButtonRightStickTouch, 0x0400)
        XCTAssertEqual(ProtocolConstants.extButtonLeftGripTouch, 0x0800)
        XCTAssertEqual(ProtocolConstants.extButtonRightGripTouch, 0x1000)
        let everyKnownBit = ProtocolConstants.extButtonRightPaddle1 | ProtocolConstants.extButtonLeftPaddle1
            | ProtocolConstants.extButtonRightPaddle2 | ProtocolConstants.extButtonLeftPaddle2
            | ProtocolConstants.extButtonMisc1 | ProtocolConstants.extButtonLeftPadClick
            | ProtocolConstants.extButtonRightPadClick | ProtocolConstants.extButtonLeftTriggerClick
            | ProtocolConstants.extButtonRightTriggerClick | ProtocolConstants.extButtonLeftStickTouch
            | ProtocolConstants.extButtonRightStickTouch | ProtocolConstants.extButtonLeftGripTouch
            | ProtocolConstants.extButtonRightGripTouch
        XCTAssertEqual(ProtocolConstants.extButtonsKnownMask, everyKnownBit)
        XCTAssertEqual(ProtocolConstants.extButtonsKnownMask, 0x1FFF, "bits 0x2000 and up are reserved")
    }

    func testOpcodeValuesMatchSatelliteTypesHeader() {
        XCTAssertEqual(ProtocolConstants.msgInput, 0x0001)
        XCTAssertEqual(ProtocolConstants.msgHeartbeat, 0x0002)
        XCTAssertEqual(ProtocolConstants.msgHeartbeatAck, 0x0003)
        XCTAssertEqual(ProtocolConstants.msgRumble, 0x0009)
        XCTAssertEqual(ProtocolConstants.msgMotion, 0x000A)
        XCTAssertEqual(ProtocolConstants.msgBattery, 0x000B)
        XCTAssertEqual(ProtocolConstants.msgTouchpad, 0x000C)
        XCTAssertEqual(ProtocolConstants.msgLightbar, 0x000D)
        XCTAssertEqual(ProtocolConstants.msgSessionClose, 0x000F)
        XCTAssertEqual(ProtocolConstants.msgTriggerEffects, 0x0010)
        XCTAssertEqual(ProtocolConstants.msgPlayerLeds, 0x0011)
        XCTAssertEqual(ProtocolConstants.msgMicAudio, 0x0012)
        XCTAssertEqual(ProtocolConstants.msgSpeakerAudio, 0x0013)
        XCTAssertEqual(ProtocolConstants.msgMicLed, 0x0014)
        XCTAssertEqual(ProtocolConstants.msgHapticAudio, 0x0015)
        XCTAssertEqual(ProtocolConstants.msgPointer, 0x0016)
        XCTAssertEqual(ProtocolConstants.msgPointerRefused, 0x0017)
        XCTAssertEqual(ProtocolConstants.pointerRefusedPayloadBytes, 1)
        XCTAssertEqual(ProtocolConstants.msgScreenState, 0x0018)
        XCTAssertEqual(ProtocolConstants.screenStatePayloadBytes, 4)
        XCTAssertEqual(ProtocolConstants.heartbeatV6PayloadBytes, 4)
        XCTAssertEqual(ProtocolConstants.defaultScreenPort, 9880)
    }

    func testVersionTwoFrameAndPayloadSizesMatchContract() {
        XCTAssertEqual(ProtocolConstants.pointerPayloadBytes, 18)
        XCTAssertEqual(ProtocolConstants.pointerFinger0Active, 0x01)
        XCTAssertEqual(ProtocolConstants.pointerFinger1Active, 0x02)
        XCTAssertEqual(ProtocolConstants.pointerButtonLeft, 0x01)
        XCTAssertEqual(ProtocolConstants.pointerButtonRight, 0x02)
        XCTAssertEqual(ProtocolConstants.pointerButtonMiddle, 0x04)
        XCTAssertEqual(ProtocolConstants.scrollUnitsPerNotch, 120)
        XCTAssertEqual(ProtocolConstants.triggerEffectBlockBytes, 11)
        XCTAssertEqual(ProtocolConstants.triggerEffectsPayloadBytes, 23)
        XCTAssertEqual(ProtocolConstants.playerLedsPayloadBytes, 2)
        XCTAssertEqual(ProtocolConstants.micLedPayloadBytes, 2)
        XCTAssertEqual(ProtocolConstants.udpDatagramMaxBytes, 1500)
        XCTAssertEqual(ProtocolConstants.udpMaxInnerPayloadBytes, 1472)
    }

    func testWireSizesMatchContract() {
        XCTAssertEqual(ProtocolConstants.headerSize, 8)
        XCTAssertEqual(ProtocolConstants.innerHeaderSize, 4)
        XCTAssertEqual(ProtocolConstants.authTagSize, 16)
        XCTAssertEqual(ProtocolConstants.cryptoKeySize, 32)
        XCTAssertEqual(ProtocolConstants.cryptoNonceSize, 12)
        XCTAssertEqual(ProtocolConstants.sessionSaltSize, 8)
        XCTAssertEqual(ProtocolConstants.inputPayloadBytes, 13)
        XCTAssertEqual(ProtocolConstants.inputPayloadBytesV4, 17)
        XCTAssertEqual(ProtocolConstants.motionPayloadBytes, 17)
        XCTAssertEqual(ProtocolConstants.batteryPayloadBytes, 3)
        // 15 post-ctrlIdx bytes = 16-byte inner payload; the trailing
        // eventTimeMs u32 is the protocol-1 addition (12-byte bodies dropped).
        XCTAssertEqual(ProtocolConstants.touchpadPayloadBytes, 15)
        XCTAssertEqual(ProtocolConstants.heartbeatAckPayloadBytes, 6)
        XCTAssertEqual(ProtocolConstants.rumblePayloadBytes, 7)
        XCTAssertEqual(ProtocolConstants.lightbarPayloadBytes, 4)
    }

    func testLivenessAndLatencyThresholds() {
        XCTAssertEqual(ProtocolConstants.heartbeatIntervalMs, 2000)
        XCTAssertEqual(ProtocolConstants.heartbeatMissNotResponding, 2)
        XCTAssertEqual(ProtocolConstants.heartbeatMissMax, 5)
        XCTAssertEqual(ProtocolConstants.latencyWindowCapacity, 64)
        XCTAssertEqual(ProtocolConstants.counterRepushThreshold, 0xF000_0000)
    }

    func testCapabilityBitsAndControllerTypes() {
        XCTAssertEqual(ProtocolConstants.capAnalogTriggers, 0x0001)
        XCTAssertEqual(ProtocolConstants.capRumble, 0x0002)
        XCTAssertEqual(ProtocolConstants.capMotion, 0x0004)
        XCTAssertEqual(ProtocolConstants.capLightbar, 0x0008)
        XCTAssertEqual(ProtocolConstants.capTriggerEffects, 0x0010)
        XCTAssertEqual(ProtocolConstants.capPlayerLeds, 0x0020)
        XCTAssertEqual(ProtocolConstants.capMic, 0x0040)
        XCTAssertEqual(ProtocolConstants.capSpeaker, 0x0080)
        XCTAssertEqual(ProtocolConstants.capHapticAudio, 0x0100)
        XCTAssertEqual(ProtocolConstants.capExtendedButtons, 0x0200)
        XCTAssertEqual(ProtocolConstants.controllerTypeXbox, 0)
        XCTAssertEqual(ProtocolConstants.controllerTypePlayStation, 1)
        XCTAssertEqual(ProtocolConstants.controllerTypeDualSense, 2)
        XCTAssertEqual(ProtocolConstants.controllerTypeSwitchPro, 3)
        XCTAssertEqual(ProtocolConstants.controllerTypeDualSenseEdge, 4)
        XCTAssertEqual(ProtocolConstants.maxControllersPerConnection, 16)
    }

    func testBatteryWireConstants() {
        XCTAssertEqual(BatteryStatus.unknown.rawValue, 0)
        XCTAssertEqual(BatteryStatus.discharging.rawValue, 1)
        XCTAssertEqual(BatteryStatus.charging.rawValue, 2)
        XCTAssertEqual(BatteryStatus.full.rawValue, 3)
        XCTAssertEqual(BatteryStatus.wired.rawValue, 4)
        XCTAssertEqual(ProtocolConstants.batteryLevelUnknown, 0xFF)
    }

    func testApplyResultWireStringsRoundTrip() {
        // Protocol constants, never localized (contract §Session).
        let pairs: [(ApplyResult, String)] = [
            (.ok, "ok"),
            (.noSlots, "noSlots"),
            (.pluginFailed, "pluginFailed"),
            (.replugFailed, "replugFailed"),
            (.backendUnavailable, "backendUnavailable"),
            (.invalidType, "invalidType"),
            (.invalidIndex, "invalidIndex")
        ]
        for (result, name) in pairs {
            XCTAssertEqual(result.wireName, name)
            XCTAssertEqual(ApplyResult(wireName: name), result)
        }
        // A result string a newer server invented maps to .unknown, not a guess.
        XCTAssertEqual(ApplyResult(wireName: "hologramFailed"), .unknown)
    }

    func testApplyResultLiveness() {
        // ok and replugFailed keep streams flowing (previous pad still in
        // force); everything else means the slot is not plugged.
        XCTAssertTrue(ApplyResult.ok.slotIsLive)
        XCTAssertTrue(ApplyResult.replugFailed.slotIsLive)
        XCTAssertFalse(ApplyResult.noSlots.slotIsLive)
        XCTAssertFalse(ApplyResult.pluginFailed.slotIsLive)
        XCTAssertFalse(ApplyResult.backendUnavailable.slotIsLive)
        XCTAssertFalse(ApplyResult.invalidType.slotIsLive)
        XCTAssertFalse(ApplyResult.invalidIndex.slotIsLive)
        XCTAssertFalse(ApplyResult.unknown.slotIsLive)
    }

    func testTouchpadModeWireStrings() {
        XCTAssertEqual(TouchpadMode.ds4.wireName, "ds4")
        XCTAssertEqual(TouchpadMode.mouse.wireName, "mouse")
        XCTAssertEqual(TouchpadMode.off.wireName, "off")
        XCTAssertEqual(TouchpadMode(wireName: "ds4"), .ds4)
        XCTAssertEqual(TouchpadMode(wireName: "mouse"), .mouse)
        XCTAssertEqual(TouchpadMode(wireName: "off"), .off)
        // Unknown modes gate to off — the server's default too.
        XCTAssertEqual(TouchpadMode(wireName: "hover"), .off)
    }

    func testAuthCodesAndHostDenyReasons() {
        XCTAssertEqual(ProtocolConstants.authCodeNotPaired, "NOT_PAIRED")
        XCTAssertEqual(ProtocolConstants.authCodeBadProof, "BAD_PROOF")
        XCTAssertEqual(ProtocolConstants.hostDenyNotSupported, "notSupported")
        XCTAssertEqual(ProtocolConstants.hostDenyDisabledByHost, "disabledByHost")
        XCTAssertEqual(ProtocolConstants.hostDenyBackendUnavailable, "backendUnavailable")
        XCTAssertEqual(ProtocolConstants.hostDenyDenied, "denied")
    }
}
