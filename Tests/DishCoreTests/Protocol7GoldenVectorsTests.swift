// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.
//
// Cross-repo pinned golden vectors for Protocol 7 wire frames (0x0019-0x0020,
// MediaKind::Cursor 0x07), Protocol 8 multi-stream/Cast JSON DTOs, and
// 64-bit ASCII-lowercase FNV-1a fallback artwork palette hashing (12 vectors).

import DishCore
import Foundation
import XCTest

final class Protocol7GoldenVectorsTests: XCTestCase {

    // MARK: - Protocol 7 UDP 9876 Input Golden Hex Vectors (1-4)

    func testProtocol7InputGoldenHexVectors() throws {
        // 1. 0x0019 MSG_KEYBOARD (14 B)
        let kbPayload = Protocol7Wire.encodeKeyboard(
            KeyboardPacket(hidUsage: 0x0006, flags: .keyDown, modifiers: .leftControl, seq: 42, eventTimeUs: 0x0102_0304)
        )
        assertHex(
            PacketCodec.innerFrame(msgType: ProtocolConstants.msgKeyboard, payload: kbPayload),
            "00 19 00 0A 06 00 01 01 2A 00 04 03 02 01",
            "0x0019 MSG_KEYBOARD"
        )
        // 2. 0x001A MSG_TEXT (10 B)
        let textPayload = try XCTUnwrap(Protocol7Wire.encodeText(seq: 7, text: "Hi"))
        assertHex(
            PacketCodec.innerFrame(msgType: ProtocolConstants.msgText, payload: textPayload),
            "00 1A 00 06 07 00 02 00 48 69",
            "0x001A MSG_TEXT"
        )
        // 3. 0x001B MSG_POINTER_ABS (20 B)
        let absPayload = Protocol7Wire.encodePointerAbs(PointerAbsPacket(
            normX: 0x8000, normY: 0x4000, buttons: .left, flags: 0x07, wheelV: -120, wheelH: 60, seq: 5, eventTimeUs: 100_000
        ))
        assertHex(
            PacketCodec.innerFrame(msgType: ProtocolConstants.msgPointerAbs, payload: absPayload),
            "00 1B 00 10 00 80 00 40 01 07 88 FF 3C 00 05 00 A0 86 01 00",
            "0x001B MSG_POINTER_ABS"
        )
        // 4. 0x001C MSG_POINTER_REL (18 B)
        let relPayload = Protocol7Wire.encodePointerRel(PointerRelPacket(
            dx: -15, dy: 24, buttons: .right, flags: 0x03, wheelV: 120, wheelH: -60, eventTimeUs: 1_000_000
        ))
        assertHex(
            PacketCodec.innerFrame(msgType: ProtocolConstants.msgPointerRel, payload: relPayload),
            "00 1C 00 0E F1 FF 18 00 02 03 78 00 C4 FF 40 42 0F 00",
            "0x001C MSG_POINTER_REL"
        )
    }

    // MARK: - Protocol 7 Touch, Pen, Clipboard & Mode Vectors (5-8)

    func testProtocol7TouchPenClipboardModeGoldenHexVectors() throws {
        // 5. 0x001D MSG_TOUCH (22 B)
        let contact = TouchContactV7(
            pointerId: 1, eventType: 1, rotationDeg: 0xFF, normX: 0x4000, normY: 0x8000, pressure: 0xFFFF, contactRadius: 20
        )
        let touchPayload = try XCTUnwrap(Protocol7Wire.encodeTouch(contacts: [contact], displayTarget: 0))
        assertHex(
            PacketCodec.innerFrame(msgType: ProtocolConstants.msgTouch, payload: touchPayload),
            "00 1D 00 12 01 00 00 00 01 00 00 00 01 FF 00 40 00 80 FF FF 14 00",
            "0x001D MSG_TOUCH"
        )
        // 6. 0x001E MSG_PEN (22 B)
        let penPayload = Protocol7Wire.encodePen(PenPacketV7(
            eventType: 2, toolAndBtns: 0x11, normX: 0x2000, normY: 0x6000, pressure: 0x8000,
            tiltXDeg: -30, tiltYDeg: 45, rotationDeg: 180, eventTimeUs: 1000
        ))
        assertHex(
            PacketCodec.innerFrame(msgType: ProtocolConstants.msgPen, payload: penPayload),
            "00 1E 00 12 02 11 00 20 00 60 00 80 E2 FF 2D 00 B4 00 E8 03 00 00",
            "0x001E MSG_PEN"
        )
        // 7. 0x001F MSG_CLIPBOARD (16 B)
        let clipChunks = Protocol7Wire.encodeClipboardChunks(transferId: 0x1122_3344, text: "OK")
        XCTAssertEqual(clipChunks.count, 1)
        assertHex(
            PacketCodec.innerFrame(msgType: ProtocolConstants.msgClipboard, payload: clipChunks[0]),
            "00 1F 00 0C 11 22 33 44 00 00 00 01 00 00 4F 4B",
            "0x001F MSG_CLIPBOARD"
        )
        // 8. 0x0020 MSG_SESSION_MODE (12 B)
        let modePayload = Protocol7Wire.encodeSessionMode(
            SessionModePacket(mode: .game, reason: .gameLaunched, flags: 0x0003, screenEpoch: 42)
        )
        assertHex(
            PacketCodec.innerFrame(msgType: ProtocolConstants.msgSessionMode, payload: modePayload),
            "00 20 00 08 01 02 00 03 00 00 00 2A",
            "0x0020 MSG_SESSION_MODE"
        )
    }

    // MARK: - Protocol 7 UDP 9880 Cursor Golden Hex Vectors (9-11)

    func testProtocol7CursorGoldenHexVectors() {
        // 9. MediaKind::Cursor 0x07 Pos (12 B)
        let cursorPos = ScreenWire.encodeCursor(ScreenCursorPacket(
            flags: .visible,
            shapeGen: 3,
            x: 960,
            y: 540,
            hotspotX: 0,
            hotspotY: 0
        ))
        assertHex(cursorPos, "07 01 00 03 03 C0 02 1C 00 00 00 00", "Cursor 0x07 Pos")

        // 10. MediaKind::Cursor 0x07 Std (13 B)
        let cursorStd = ScreenWire.encodeCursor(ScreenCursorPacket(
            flags: [.visible, .standardShape],
            shapeGen: 4,
            x: -10,
            y: 20,
            hotspotX: 4,
            hotspotY: 8,
            standardShapeId: ScreenStandardCursorShape.ibeam.rawValue
        ))
        assertHex(cursorStd, "07 05 00 04 FF F6 00 14 00 04 00 08 02", "Cursor 0x07 Std")

        // 11. MediaKind::Cursor 0x07 Shape (22 B)
        let cursorShape = ScreenWire.encodeCursor(ScreenCursorPacket(
            flags: [.visible, .hasShape],
            shapeGen: 5,
            x: 100,
            y: 200,
            hotspotX: 0,
            hotspotY: 0,
            shape: ScreenCursorShapeChunk(
                width: 1,
                height: 1,
                chunkIndex: 0,
                chunkTotal: 1,
                bytes: Data([0x4F, 0xE3, 0xFF, 0xFF])
            )
        ))
        assertHex(
            cursorShape,
            "07 03 00 05 00 64 00 C8 00 00 00 00 00 01 00 01 00 01 4F E3 FF FF",
            "Cursor 0x07 Shape"
        )
    }

    func testSessionPointerV7And32ByteSessionSaltHkdf() {
        let sample = TouchpadSample(
            finger0: TouchpadFinger(active: true, id: 1, x: 500, y: 250),
            finger1: .none,
            buttonPressed: false
        )
        let v7 = Protocol7Wire.encodeSessionPointerV7(
            sample: sample,
            eventTimeMs: 1234,
            scrollV: 120,
            scrollH: -60,
            eventTimeUs: 999_000
        )
        XCTAssertEqual(v7.count, ProtocolConstants.pointerPayloadBytesV7)
        let salt32 = Data(repeating: 0xAB, count: 32)
        let key1 = SessionCrypto.deriveSessionKey(pairingKey: Data(repeating: 0x11, count: 32), salt: salt32, token: 77)
        let key2 = SessionCrypto.deriveSessionKey(pairingKey: Data(repeating: 0x11, count: 32), salt: salt32, token: 77)
        XCTAssertEqual(key1, key2)
    }

    // MARK: - All 12 Canonical 64-Bit ASCII-Lowercase FNV-1a Fallback Art Vectors

    func testAllTwelveFnv1aFallbackArtGoldenVectorsMatchCrossRepo() {
        let vectors: [(appId: String, hash: UInt64, index: Int)] = [
            ("", 0xCBF2_9CE4_8422_2325, 5),
            ("gog:1207658924", 0x2A6E_E0DF_6C7A_2C00, 0),
            ("steam:1245620", 0xDA4A_749B_03C5_6EC1, 1),
            ("STEAM:1245620", 0xDA4A_749B_03C5_6EC1, 1),
            ("ubisoft:5059", 0xC0DB_1C8A_8394_62B2, 2),
            ("desktop", 0xE177_654E_8AEB_6B13, 3),
            ("steam:367520", 0x3616_0579_05AE_DAE4, 4),
            ("steam:1145360", 0xF17B_41CA_03D5_C1A5, 5),
            ("playnite:00000000-0000-0000-0000-000000000001", 0x9682_6A60_CBF7_B43E, 6),
            ("steam:1091500", 0xCC20_76BA_6F0B_F68F, 7),
            ("app:Über-Spiel", 0xE533_4499_1DC4_7318, 0),
            ("app:日本語ゲーム", 0x5264_90D0_A52B_1D5F, 7)
        ]
        for vector in vectors {
            XCTAssertEqual(
                AppFallbackPalette.fnv1a64(vector.appId),
                vector.hash,
                "FNV-1a mismatch for \(vector.appId)"
            )
            XCTAssertEqual(
                AppFallbackPalette.paletteIndex(for: vector.appId),
                vector.index,
                "Palette index mismatch for \(vector.appId)"
            )
        }
    }

    // MARK: - Protocol 8 Multi-Stream & Cast JSON DTO Contracts

    func testProtocol8MultiStreamStateJsonContract() throws {
        let stateJson = """
        {
          "epoch": 12,
          "video": { "on": "self" },
          "audio": { "route": "picture", "on": "self" },
          "multiStream": { "enabled": true, "maxStreams": 4, "maxVirtualDisplays": 2, "panicMuteActive": false },
          "capacity": { "activeStreams": 2, "maxStreams": 4, "activeVirtualDisplays": 1, "maxVirtualDisplays": 2 },
          "displays": [
            { "id": "disp-1", "name": "Display 1", "isVirtual": false, "isPrimary": true, "width": 2560, "height": 1440, "refreshHz": 120 },
            { "id": "vdd-1", "name": "Virtual Display 1", "isVirtual": true, "width": 1920, "height": 1080, "refreshHz": 60 }
          ],
          "streams": [
            {
              "id": 101, "displayId": "disp-1", "displayName": "Display 1", "isSelf": true,
              "deviceId": "mac-1", "deviceName": "MacBook", "inputMode": "interactive",
              "playerSlot": 1, "width": 2560, "height": 1440, "fps": 120
            }
          ],
          "roster": [
            {
              "streamId": 101, "deviceId": "mac-1", "deviceName": "MacBook",
              "displayId": "disp-1", "displayName": "Display 1",
              "isSelf": true, "isAdmin": true, "inputMode": "interactive", "playerSlot": 1
            },
            {
              "streamId": 102, "deviceId": "tv-1", "deviceName": "Living Room TV",
              "displayId": "disp-1", "displayName": "Display 1",
              "isSelf": false, "isAdmin": false, "inputMode": "gamepad_only", "playerSlot": 2
            }
          ]
        }
        """
        let state = try JSONDecoder().decode(ScreenStateResponse.self, from: Data(stateJson.utf8))
        XCTAssertEqual(state.multiStream?.enabled, true)
        XCTAssertEqual(state.capacity?.activeStreams, 2)
        XCTAssertEqual(state.displays.count, 2)
        XCTAssertEqual(state.streams.first?.inputMode, .interactive)
        XCTAssertEqual(state.roster.count, 2)
        XCTAssertEqual(state.roster[1].inputMode, .gamepadOnly)
        XCTAssertEqual(MultiStreamAudioRoute.fromLegacy(.picture), .withStream)
        XCTAssertEqual(MultiStreamAudioRoute.fromLegacy(.device), .deviceOnly)
        XCTAssertEqual(MultiStreamAudioRoute.fromLegacy(.off), .off)
    }

    func testProtocol8CastTargetsJsonContract() throws {
        let targetsJson = """
        {
          "searching": false,
          "castBlocked": false,
          "targets": [
            {
              "id": "cast:tv1",
              "kind": "cast",
              "name": "Living Room TV",
              "model": "Google TV",
              "capabilityTier": "android-tv",
              "nativeDish": { "deviceId": "atv-1", "name": "Living Room TV", "online": true, "platform": "androidtv" }
            }
          ]
        }
        """
        let targets = try JSONDecoder().decode(ScreenTargetsResponse.self, from: Data(targetsJson.utf8))
        XCTAssertFalse(targets.castBlocked)
        XCTAssertEqual(targets.targets.first?.capabilityTier, "android-tv")
        XCTAssertEqual(targets.targets.first?.nativeDish?.deviceId, "atv-1")
    }

    private func assertHex(_ actual: Data, _ expectedHex: String, _ label: String) {
        let hex = actual.map { String(format: "%02X", locale: Locale(identifier: "en_US_POSIX"), $0) }
            .joined(separator: " ")
        XCTAssertEqual(hex, expectedHex, label)
    }
}
