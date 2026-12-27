// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Foundation
import XCTest
@testable import DishCore

final class Protocol7AndMultiProtocolTests: XCTestCase {

    func testProtocol7PointerV7AndInputRoundTrips() {
        let touch = TouchpadSample(
            finger0: TouchpadFinger(active: true, id: 7, x: 400, y: 300),
            finger1: TouchpadFinger(active: false, id: 0, x: 0, y: 0),
            buttonPressed: true,
            rightButtonPressed: false
        )
        let encoded = Protocol7Wire.encodeSessionPointerV7(
            sample: touch,
            eventTimeMs: 123_456,
            scrollV: -120,
            scrollH: 240,
            eventTimeUs: 9_876_543
        )
        XCTAssertEqual(encoded.count, 24)

        let key = KeyboardPacket(hidUsage: 0x04, flags: [.keyDown], modifiers: [.leftControl, .leftShift], seq: 42, eventTimeUs: 777)
        XCTAssertEqual(Protocol7Wire.encodeKeyboard(key).count, ProtocolConstants.keyboardPayloadBytes)

        let abs = PointerAbsPacket(normX: 32768, normY: 16384, buttons: .left, flags: 0x03, wheelV: 0, wheelH: 0, seq: 9, eventTimeUs: 888)
        XCTAssertEqual(Protocol7Wire.encodePointerAbs(abs).count, ProtocolConstants.pointerAbsPayloadBytes)

        let rel = PointerRelPacket(dx: -15, dy: 25, buttons: .right, flags: 0x05, wheelV: 120, wheelH: -60, eventTimeUs: 999)
        XCTAssertEqual(Protocol7Wire.encodePointerRel(rel).count, ProtocolConstants.pointerRelPayloadBytes)

        let mode = SessionModePacket(mode: .desktop, reason: .gameExited, flags: 0, screenEpoch: 11)
        let modeBytes = Protocol7Wire.encodeSessionMode(mode)
        XCTAssertEqual(Protocol7Wire.parseSessionMode(modeBytes), mode)
    }

    func testProtocol7ClipboardChunkingAndDecode() {
        let text = String(repeating: "Dish-Clipboard-UTF8-", count: 80)
        let chunks = Protocol7Wire.encodeClipboardChunks(transferId: 99, text: text)
        XCTAssertGreaterThan(chunks.count, 1)
        var reassembled = Data()
        for (idx, chunk) in chunks.enumerated() {
            let decoded = Protocol7Wire.parseClipboardChunk(chunk)
            XCTAssertEqual(decoded?.transferId, 99)
            XCTAssertEqual(decoded?.chunkIdx, UInt16(idx))
            XCTAssertEqual(decoded?.chunkTotal, UInt16(chunks.count))
            if let slice = decoded?.utf8Chunk {
                reassembled.append(slice)
            }
        }
        XCTAssertEqual(String(data: reassembled, encoding: .utf8), text)
    }

    func testMacKeyCodeMapSwapCommandControlAndMoonlightModifiers() {
        XCTAssertEqual(MacKeyCodeMap.hidUsage(forMacKeyCode: 55, swapCmdCtrl: false), 0xE3)
        XCTAssertEqual(MacKeyCodeMap.hidUsage(forMacKeyCode: 55, swapCmdCtrl: true), 0xE0)
        XCTAssertEqual(MacKeyCodeMap.hidUsage(forMacKeyCode: 59, swapCmdCtrl: false), 0xE0)
        XCTAssertEqual(MacKeyCodeMap.hidUsage(forMacKeyCode: 59, swapCmdCtrl: true), 0xE3)
        XCTAssertEqual(MacKeyCodeMap.hidUsage(forMacKeyCode: 0, swapCmdCtrl: false), 0x04)
        XCTAssertEqual(MacKeyCodeMap.win32VirtualKey(forHidUsage: 0x04), 0x41)
        let mods = MacKeyCodeMap.moonlightModifiers(from: [.leftShift, .leftControl, .leftAlt, .leftMeta])
        XCTAssertEqual(mods, 0x01 | 0x02 | 0x04 | 0x08)
    }

    private func detectVendor(
        _ serverVersion: String,
        appVersion: String? = nil,
        virtualDisplay: Bool = false,
        otp: Bool = false,
        permission: Bool = false,
        punktfunk: Bool = false
    ) -> MoonlightVendorKind {
        MoonlightVendorDetector.detect(
            appVersion: appVersion,
            gfeVersion: nil,
            serverVersion: serverVersion,
            hostname: "Den PC",
            hasVirtualDisplayMarker: virtualDisplay,
            hasOtpMarker: otp,
            hasPermissionMarker: permission,
            hasPunktfunkMarker: punktfunk
        )
    }

    func testMoonlightVendorDetectionAndStreamConfig() {
        XCTAssertEqual(detectVendor("Apollo 0.3.2", appVersion: "7.1.431.-1", virtualDisplay: true, otp: true, permission: true), .apollo)
        XCTAssertEqual(detectVendor("Vibepollo 1.0", virtualDisplay: true), .vibepollo)
        XCTAssertEqual(detectVendor("Sunshine 2026.1"), .sunshine)
        XCTAssertEqual(detectVendor("Wolf 0.4"), .wolf)
        XCTAssertEqual(detectVendor("Punktfunk 0.2", punktfunk: true), .punktfunk)
        XCTAssertEqual(MoonlightVendorDetector.surroundAudioInfo(channels: 2), String(0x0003_0002))
        XCTAssertEqual(MoonlightVendorDetector.surroundAudioInfo(channels: 6), String(0x003F_0006))
        XCTAssertEqual(MoonlightVendorDetector.surroundAudioInfo(channels: 8), String(0x063F_0008))
    }

    func testMoonlightStreamConfigApolloHdrAndSurround() {
        let info = MoonlightServerInfo(
            hostname: "Den PC",
            uniqueId: "apollo-1",
            pairStatus: 1,
            currentGame: 0,
            state: "SUNSHINE_SERVER_FREE",
            serverCodecModeSupport: MoonlightCodecSupportFlags.h264
                | MoonlightCodecSupportFlags.hevc
                | MoonlightCodecSupportFlags.hevcMain10
                | MoonlightCodecSupportFlags.av1Main10,
            vendor: .apollo,
            supportsVirtualDisplay: true
        )
        var quick = StreamQuickSettings()
        quick.soundFormat = .surround51
        let cfg = MoonlightStreamConfig.forScreenStream(
            displayWidth: 2560,
            displayHeight: 1440,
            displayRefreshHz: 120,
            displaySupportsHdr10: true,
            supportsAv1Decode: true,
            serverInfo: info,
            quickSettings: quick
        )
        XCTAssertEqual(cfg.width, 2560)
        XCTAssertEqual(cfg.height, 1440)
        XCTAssertEqual(cfg.fps, 120)
        XCTAssertTrue(cfg.hdr10)
        XCTAssertTrue(cfg.virtualDisplay)
        XCTAssertTrue(cfg.doubleRefresh)
        XCTAssertEqual(cfg.audioChannels, 6)
    }

    func testMoonlightRtpVideoAndAudioCryptoRoundTrip() throws {
        var rtp = Data(count: 12 + 16 + 8 + 10)
        rtp[0] = 0x80
        rtp[1] = 96
        rtp[2] = 0x00
        rtp[3] = 0x05 // seq 5
        // NV_VIDEO_PACKET at offset 12: frameIndex=7, flags=SOF|EOF|PIC
        rtp[12] = 0x00
        rtp[13] = 0x01 // streamPacketIndex = 1 (shifted >> 8)
        rtp[16] = 7 // frameIndex = 7
        rtp[20] = MoonlightVideoPacketHeader.flagStartOfFrame
            | MoonlightVideoPacketHeader.flagEndOfFrame
            | MoonlightVideoPacketHeader.flagContainsPicData
        // fecInfo at offset 24: dataShards=4 (<<22), shardIdx=0 (<<12), fecPct=20 (<<4)
        let fecInfo: UInt32 = (4 << 22) | (0 << 12) | (20 << 4)
        rtp[24] = UInt8(truncatingIfNeeded: fecInfo)
        rtp[25] = UInt8(truncatingIfNeeded: fecInfo >> 8)
        rtp[26] = UInt8(truncatingIfNeeded: fecInfo >> 16)
        rtp[27] = UInt8(truncatingIfNeeded: fecInfo >> 24)

        try rtp.withUnsafeBytes { raw in
            let header = try XCTUnwrap(MoonlightRtpHeader.parse(raw))
            XCTAssertEqual(header.sequenceNumber, 5)
            let video = try XCTUnwrap(MoonlightVideoPacketHeader.parse(raw, offset: header.headerBytes))
            XCTAssertEqual(video.frameIndex, 7)
            XCTAssertEqual(video.fecDataShards, 4)
            XCTAssertEqual(video.fecPercentage, 20)
            XCTAssertEqual(video.payloadOffset, 12 + 16)
            XCTAssertTrue(video.hasFrameHeaderPrefix)
            XCTAssertEqual(video.bitstreamOffset, 12 + 16 + 8)
        }
    }

    func testMoonlightAudioCryptoRoundTrip() throws {
        let key = Data((0 ..< 16).map(UInt8.init))
        let plaintext = Data("Hello 5ms Opus audio frame".utf8)
        let encrypted = try XCTUnwrap(MoonlightAudioCrypto.encryptCbc(
            plaintext: plaintext,
            rikey: key,
            rikeyId: 1000,
            rtpSequence: 42
        ))
        var decrypted = Data(count: encrypted.count)
        let outLen = encrypted.withUnsafeBytes { encRaw in
            decrypted.withUnsafeMutableBytes { decRaw in
                MoonlightAudioCrypto.decryptCbc(
                    ciphertext: encRaw,
                    rikey: key,
                    rikeyId: 1000,
                    rtpSequence: 42,
                    into: decRaw
                )
            }
        }
        XCTAssertEqual(outLen, plaintext.count)
        XCTAssertEqual(decrypted.prefix(outLen ?? 0), plaintext)
    }

    func testMoonlightExtendedEventsParseCleanly() {
        // 0x5503 DualSense adaptive triggers: [type u16 LE][len u16 LE][ctrl u16 LE][flags u8][typeL u8][typeR u8][10B L][10B R]
        var trig = ByteWriter(capacity: 32)
        trig.u16LE(MoonlightProtocol.eventAdaptiveTriggers)
        trig.u16LE(25)
        trig.u16LE(1)
        trig.u8(0x0C)
        trig.u8(0x02)
        trig.u8(0x06)
        for _ in 0 ..< 10 {
            trig.u8(0x22)
        }
        for _ in 0 ..< 10 {
            trig.u8(0x33)
        }
        if case let .adaptiveTriggers(ctrl, flags, typeL, typeR, left, right) = decodeMoonlightEvent(trig.data) {
            XCTAssertEqual(ctrl, 1)
            XCTAssertEqual(flags, 0x0C)
            XCTAssertEqual(typeL, 0x02)
            XCTAssertEqual(typeR, 0x06)
            XCTAssertEqual(left.count, 11)
            XCTAssertEqual(right.count, 11)
        } else {
            XCTFail("Expected .adaptiveTriggers")
        }

        var leds = ByteWriter(capacity: 8)
        leds.u16LE(MoonlightProtocol.eventPlayerLeds)
        leds.u16LE(3)
        leds.u16LE(2)
        leds.u8(0x04)
        XCTAssertEqual(decodeMoonlightEvent(leds.data), .playerLeds(controller: 2, mask: 0x04))
    }

    func testMoonlightHdrModeEventParsesMetadata() {
        var hdr = ByteWriter(capacity: 32)
        hdr.u16LE(MoonlightProtocol.eventHdrMode)
        hdr.u16LE(25)
        hdr.u8(1)
        for _ in 0 ..< 8 {
            hdr.u16LE(0)
        }
        hdr.u16LE(1000) // maxDisplayLuminance
        hdr.u16LE(1)
        hdr.u16LE(800)
        hdr.u16LE(400)
        if case let .hdrMode(enabled, meta) = decodeMoonlightEvent(hdr.data) {
            XCTAssertTrue(enabled)
            XCTAssertEqual(meta?.maxDisplayLuminance, 1000)
        } else {
            XCTFail("Expected .hdrMode")
        }
    }

    func testStreamQuickSettingsDefaultsAndRoundTrip() throws {
        let def = StreamQuickSettings()
        XCTAssertTrue(def.isAllAuto)
        var custom = def
        custom.resolution = .r1440p
        custom.maxBitrateKbps = 50000
        custom.pacingMode = .lowestLatency
        XCTAssertFalse(custom.isAllAuto)
        let data = try JSONEncoder().encode(custom)
        let decoded = try JSONDecoder().decode(StreamQuickSettings.self, from: data)
        XCTAssertEqual(decoded, custom)
    }
}
