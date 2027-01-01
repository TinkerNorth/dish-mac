// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.
//
// Cross-repo pinned golden vectors for Protocol 7 wire frames (0x0019-0x0020,
// MediaKind::Cursor 0x07), Protocol 8 live Satellite multi-stream/Cast JSON DTOs,
// and 64-bit ASCII-lowercase FNV-1a fallback artwork palette hashing (12 vectors).

import DishCore
import Foundation
import XCTest

final class Protocol7GoldenVectorsTests: XCTestCase {

    // MARK: - Protocol 7 UDP 9876 Input Golden Hex Vectors (1-4)

    func testProtocol7KeyboardAndTextGoldenHexVectors() throws {
        let kbPayload = Protocol7Wire.encodeKeyboard(
            KeyboardPacket(
                hidUsage: 0x0006,
                flags: .keyDown,
                modifiers: .leftControl,
                seq: 42,
                eventTimeUs: 0x0102_0304
            )
        )
        assertHex(
            PacketCodec.innerFrame(msgType: ProtocolConstants.msgKeyboard, payload: kbPayload),
            "00 19 00 0A 06 00 01 01 2A 00 04 03 02 01",
            "0x0019 MSG_KEYBOARD"
        )
        let textPayload = try XCTUnwrap(Protocol7Wire.encodeText(seq: 7, text: "Hi"))
        assertHex(
            PacketCodec.innerFrame(msgType: ProtocolConstants.msgText, payload: textPayload),
            "00 1A 00 06 07 00 02 00 48 69",
            "0x001A MSG_TEXT"
        )
    }

    func testProtocol7PointerGoldenHexVectors() {
        let absPayload = Protocol7Wire.encodePointerAbs(
            PointerAbsPacket(
                normX: 0x8000,
                normY: 0x4000,
                buttons: .left,
                flags: 0x07,
                wheelV: -120,
                wheelH: 60,
                seq: 5,
                eventTimeUs: 100_000
            )
        )
        assertHex(
            PacketCodec.innerFrame(msgType: ProtocolConstants.msgPointerAbs, payload: absPayload),
            "00 1B 00 10 00 80 00 40 01 07 88 FF 3C 00 05 00 A0 86 01 00",
            "0x001B MSG_POINTER_ABS"
        )
        let relPayload = Protocol7Wire.encodePointerRel(
            PointerRelPacket(
                dx: -15,
                dy: 24,
                buttons: .right,
                flags: 0x03,
                wheelV: 120,
                wheelH: -60,
                eventTimeUs: 1_000_000
            )
        )
        assertHex(
            PacketCodec.innerFrame(msgType: ProtocolConstants.msgPointerRel, payload: relPayload),
            "00 1C 00 0E F1 FF 18 00 02 03 78 00 C4 FF 40 42 0F 00",
            "0x001C MSG_POINTER_REL"
        )
    }

    // MARK: - Protocol 7 Touch, Pen, Clipboard & Mode Vectors (5-8)

    func testProtocol7TouchAndPenGoldenHexVectors() throws {
        let contact = TouchContactV7(
            pointerId: 1,
            eventType: 1,
            rotationDeg: 0xFF,
            normX: 0x4000,
            normY: 0x8000,
            pressure: 0xFFFF,
            contactRadius: 20
        )
        let touchPayload = try XCTUnwrap(Protocol7Wire.encodeTouch(contacts: [contact], displayTarget: 0))
        assertHex(
            PacketCodec.innerFrame(msgType: ProtocolConstants.msgTouch, payload: touchPayload),
            "00 1D 00 12 01 00 00 00 01 00 00 00 01 FF 00 40 00 80 FF FF 14 00",
            "0x001D MSG_TOUCH"
        )
        let penPayload = Protocol7Wire.encodePen(
            PenPacketV7(
                eventType: 2,
                toolAndBtns: 0x11,
                normX: 0x2000,
                normY: 0x6000,
                pressure: 0x8000,
                tiltXDeg: -30,
                tiltYDeg: 45,
                rotationDeg: 180,
                eventTimeUs: 1000
            )
        )
        assertHex(
            PacketCodec.innerFrame(msgType: ProtocolConstants.msgPen, payload: penPayload),
            "00 1E 00 12 02 11 00 20 00 60 00 80 E2 FF 2D 00 B4 00 E8 03 00 00",
            "0x001E MSG_PEN"
        )
    }

    func testProtocol7ClipboardAndModeGoldenHexVectors() {
        let clipChunks = Protocol7Wire.encodeClipboardChunks(transferId: 0x1122_3344, text: "OK")
        XCTAssertEqual(clipChunks.count, 1)
        assertHex(
            PacketCodec.innerFrame(msgType: ProtocolConstants.msgClipboard, payload: clipChunks[0]),
            "00 1F 00 0C 11 22 33 44 00 00 00 01 00 00 4F 4B",
            "0x001F MSG_CLIPBOARD"
        )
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
        let cursorPos = ScreenWire.encodeCursor(
            ScreenCursorPacket(flags: .visible, shapeGen: 3, x: 960, y: 540, hotspotX: 0, hotspotY: 0)
        )
        assertHex(cursorPos, "07 01 00 03 03 C0 02 1C 00 00 00 00", "Cursor 0x07 Pos")

        let cursorStd = ScreenWire.encodeCursor(
            ScreenCursorPacket(
                flags: [.visible, .standardShape],
                shapeGen: 4,
                x: -10,
                y: 20,
                hotspotX: 4,
                hotspotY: 8,
                standardShapeId: ScreenStandardCursorShape.ibeam.rawValue
            )
        )
        assertHex(cursorStd, "07 05 00 04 FF F6 00 14 00 04 00 08 02", "Cursor 0x07 Std")

        let cursorShape = ScreenWire.encodeCursor(
            ScreenCursorPacket(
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
            )
        )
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
            XCTAssertEqual(AppFallbackPalette.fnv1a64(vector.appId), vector.hash, "FNV-1a mismatch for \(vector.appId)")
            XCTAssertEqual(AppFallbackPalette.paletteIndex(for: vector.appId), vector.index, "Index mismatch for \(vector.appId)")
        }
    }

    func testFallbackMonogramGoldenVectorsMatchCanonicalSpec() {
        XCTAssertEqual(Self.monogramVectors.count, 34)
        for vector in Self.monogramVectors {
            XCTAssertEqual(AppFallbackPalette.monogram(for: vector.title), vector.expected, "Monogram mismatch for '\(vector.title)'")
        }
    }

    // MARK: - Live Satellite Protocol 8 Multi-Stream & Cast JSON DTO Contracts

    func testProtocol8LiveSatelliteMultiStreamStateJsonContract() throws {
        let state = try JSONDecoder().decode(ScreenStateResponse.self, from: Data(Self.liveSatelliteScreenStateJson.utf8))
        XCTAssertEqual(state.protocolVersion, 8)
        XCTAssertEqual(state.multiStream?.enabled, true)
        XCTAssertEqual(state.multiStream?.panicMuteActive, true)
        XCTAssertEqual(state.capacity?.activeStreams, 2)
        XCTAssertEqual(state.capacity?.activeVirtualDisplays, 1)
        XCTAssertEqual(state.displays.count, 2)
        XCTAssertEqual(state.displays[0].name, "LG OLED")
        XCTAssertTrue(state.displays[0].isPrimary)
        XCTAssertTrue(state.displays[1].isVirtual)
        XCTAssertEqual(state.streams.count, 2)
        XCTAssertTrue(state.streams[0].isSelf, "Self stream matched via streamId == stream.id")
        XCTAssertEqual(state.streams[0].displayName, "LG OLED")
        XCTAssertEqual(state.streams[0].width, 2560)
        XCTAssertEqual(state.streams[0].fps, 120)
        XCTAssertEqual(state.streams[0].inputMode, .interactive)
        XCTAssertEqual(state.roster.count, 2)
        XCTAssertTrue(state.roster[0].isAdmin)
        XCTAssertEqual(state.roster[1].inputMode, .gamepadOnly)
        XCTAssertEqual(MultiStreamAudioRoute.fromLegacy(.picture), .withStream)
        XCTAssertEqual(MultiStreamAudioRoute.fromLegacy(.device), .deviceOnly)
        XCTAssertEqual(MultiStreamAudioRoute.fromLegacy(.off), .off)
    }

    func testProtocol8RequestWireSchemasAndDisplaysContract() throws {
        let create = CreateStreamRequest(
            app: "desktop",
            displaySource: .createVirtual(width: 2560, height: 1440, refreshHz: 120, hdr10: true),
            inputPolicy: .interactive
        )
        let createObj = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(create)) as? [String: Any])
        let displaySource = try XCTUnwrap(createObj["displaySource"] as? [String: Any])
        XCTAssertEqual(displaySource["mode"] as? String, "create_virtual")
        XCTAssertEqual(displaySource["width"] as? Int, 2560)
        XCTAssertEqual(createObj["inputPolicy"] as? String, "interactive")

        let patch = PatchStreamRequest(displaySource: .attach(displayId: "disp-2"))
        let patchObj = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(patch)) as? [String: Any])
        XCTAssertEqual((patchObj["displaySource"] as? [String: Any])?["displayId"] as? String, "disp-2")

        let policyObj = try XCTUnwrap(
            JSONSerialization.jsonObject(with: JSONEncoder().encode(StreamInputPolicyRequest(inputPolicy: .gamepadOnly))) as? [String: Any]
        )
        XCTAssertEqual(policyObj["inputPolicy"] as? String, "gamepad_only")

        let displays = try JSONDecoder().decode(MultiStreamDisplaysResponse.self, from: Data(Self.liveSatelliteDisplaysJson.utf8))
        XCTAssertEqual(displays.maxVirtualDisplays, 2)
        XCTAssertEqual(displays.activeVirtualDisplays, 1)
        XCTAssertEqual(displays.virtualDisplayDriver.driverId, "virtual-display-driver")
        XCTAssertTrue(displays.virtualDisplayDriver.available)
        XCTAssertEqual(displays.displays.first?.name, "Display 1")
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
}

private extension Protocol7GoldenVectorsTests {
    /// The one list of the five clients, in its order.
    static let monogramVectors: [(title: String, expected: String)] = [
        ("The Witcher 3", "W3"),
        ("Half-Life 2", "H2"),
        ("A Plague Tale", "PT"),
        ("Cyberpunk", "CY"),
        ("Hades", "HA"),
        ("Portal", "PO"),
        ("The Matrix", "MA"),
        ("X", "X"),
        ("Cyberpunk 2077", "C2"),
        ("The", "TH"),
        ("An Untitled Game", "UG"),
        ("An Elder Scrolls Legend", "ES"),
        ("Hades II", "HI"),
        ("Balatro", "BA"),
        ("NieR:Automata", "NI"),
        ("Fate/stay night", "FN"),
        ("Half_Life", "HA"),
        ("Red Dead Redemption 2", "RD"),
        ("portal 2", "P2"),
        ("the witcher", "WI"),
        ("  Hades  ", "HA"),
        ("a b", "B"),
        ("", "?"),
        ("   ", "?"),
        ("Über", "ÜB"),
        ("日本語", "日本"),
        ("Final\u{00A0}Fantasy", "FF"),
        ("日本\u{3000}語", "日語"),
        ("Half\tLife", "HL"),
        ("e\u{0301}clair", "E\u{0301}C"),
        ("\u{1F600} Game", "\u{1F600}G"),
        ("ßeta", "SS"),
        ("inside", "IN"),
        ("über", "ÜB")
    ]

    static let liveSatelliteScreenStateJson = """
    {
      "epoch": 12,
      "protocolVersion": 8,
      "video": { "on": "self" },
      "audio": { "route": "picture", "on": "self" },
      "stream": {
        "id": 101,
        "port": 9880,
        "salt": "00112233445566778899aabbccddeeff",
        "viewerTag": "0011223344556677",
        "aead": "chacha20poly1305"
      },
      "multiStream": {
        "maxStreams": 4,
        "maxCastLanes": 2,
        "maxVirtualDisplays": 2,
        "activeVirtualDisplays": 1,
        "panicMutedGuests": true,
        "displays": [
          {
            "id": "disp-1", "kind": "physical", "label": "Display 1", "friendlyName": "LG OLED",
            "width": 2560, "height": 1440, "refreshHz": 120, "hdr10": true, "primary": true, "attachCount": 2
          },
          {
            "id": "vdd-1", "kind": "virtual", "label": "Virtual Display 1",
            "width": 1920, "height": 1080, "refreshHz": 60, "hdr10": false, "primary": false, "attachCount": 0
          }
        ],
        "streams": [
          {
            "streamId": 101, "ownerRole": "admin", "deviceId": "mac-1", "deviceName": "MacBook",
            "displaySourceId": "disp-1", "displayKind": "physical", "inputPolicy": "interactive",
            "video": { "codec": "hevc", "width": 2560, "height": 1440, "fps": 120 }
          },
          {
            "streamId": 102, "ownerRole": "guest", "deviceId": "tv-1", "deviceName": "Living Room TV",
            "displaySourceId": "disp-1", "displayKind": "physical", "inputPolicy": "gamepad_only",
            "video": { "codec": "h264", "width": 1920, "height": 1080, "fps": 60 }
          }
        ]
      }
    }
    """

    static let liveSatelliteDisplaysJson = """
    {
      "epoch": 5,
      "maxVirtualDisplays": 2,
      "activeVirtualDisplays": 1,
      "virtualDisplayDriver": {
        "id": "virtual-display-driver",
        "installed": true,
        "version": "1.2.0",
        "inDriverEncode": false,
        "maxRefreshHz": 120
      },
      "displays": [
        { "id": "disp-1", "kind": "physical", "label": "Display 1", "width": 2560, "height": 1440, "refreshHz": 120, "primary": true }
      ]
    }
    """

    func assertHex(_ actual: Data, _ expectedHex: String, _ label: String) {
        let hex = actual.map { String(format: "%02X", locale: Locale(identifier: "en_US_POSIX"), $0) }
            .joined(separator: " ")
        XCTAssertEqual(hex, expectedHex, label)
    }
}
