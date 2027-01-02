// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishTestSupport
import Foundation
import XCTest

/// Cross-client golden-vector contract suite pinned identically across all
/// five Dish clients: D-115 `FallbackArt` 34-vector monogram JSON contract,
/// `HostAddressParser` edge vectors, Moonlight RTSP/DER vectors, and
/// Protocol v6/v7/v8 negative/boundary vectors.
final class CrossClientGoldenVectorsTests: XCTestCase {

    private struct MonogramContract: Decodable {
        struct Vector: Decodable {
            let id: Int
            let title: String
            let monogram: String
        }

        let decision: String
        let vectors: [Vector]
    }

    // MARK: - D-115 FallbackArt 34-Vector Monogram Contract

    func testCanonicalD115FallbackArtMonogramFixtureAllThirtyFourVectors() throws {
        let fixture = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .appendingPathComponent("Fixtures/fallback-art-monogram.json")
        let data = try Data(contentsOf: fixture)
        let contract = try JSONDecoder().decode(MonogramContract.self, from: data)
        XCTAssertEqual(contract.decision, "D-115")
        XCTAssertEqual(contract.vectors.count, 34)
        for vector in contract.vectors {
            let actual = AppFallbackPalette.monogram(for: vector.title)
            XCTAssertEqual(actual, vector.monogram, "D-115 vector #\(vector.id) failed for '\(vector.title)'")
            XCTAssertLessThanOrEqual(actual.count, 2, "monogram must never exceed 2 grapheme clusters")
            XCTAssertFalse(actual.isEmpty, "monogram must never be empty")
        }
    }

    // MARK: - HostAddressParser Edge Vectors

    func testHostAddressParserCrossClientEdgeVectors() {
        let valid: [(input: String, host: String, port: Int?, ipv6: Bool)] = [
            ("192.168.1.20", "192.168.1.20", nil, false),
            ("100.64.0.1", "100.64.0.1", nil, false),
            ("100.64.0.1:65535", "100.64.0.1", 65535, false),
            ("100.64.0.1:1", "100.64.0.1", 1, false),
            ("gaming-pc.local", "gaming-pc.local", nil, false),
            ("gaming-pc.local:47989", "gaming-pc.local", 47989, false),
            ("[::1]:9876", "::1", 9876, true),
            ("fe80::1%en0", "fe80::1%en0", nil, true),
            ("[fe80::1%en0]:9876", "fe80::1%en0", 9876, true),
            ("[fe80::1%eth0]", "fe80::1%eth0", nil, true),
            ("[fe80::1%eth0]:9443", "fe80::1%eth0", 9443, true)
        ]
        for row in valid {
            XCTAssertEqual(
                CustomConnectionAddressParser.parse(row.input),
                .success(ParsedCustomAddress(host: row.host, port: row.port, isIpv6: row.ipv6)),
                row.input
            )
        }
        let invalid: [(String, CustomAddressError)] = [
            ("", .empty),
            ("   \t\r\n", .empty),
            ("0177.0.0.1", .invalidHost),
            ("0x7f000001", .invalidHost),
            ("0x7f.0.0.1", .invalidHost),
            ("192.168.1.1:0", .invalidPort),
            ("192.168.1.1:65536", .invalidPort),
            ("192.168.1.1:-1", .invalidPort),
            ("192.168.1.1:+80", .invalidPort),
            ("[::1]:0", .invalidPort),
            ("[::1]:65536", .invalidPort),
            ("[::1]:+80", .invalidPort),
            ("192.168.1.1\r\nHost: evil", .invalidHost),
            ("192.168.1.1/api?x=1", .invalidHost),
            ("user@192.168.1.1", .invalidHost),
            ("host.local.", .invalidHost)
        ]
        for (raw, expected) in invalid {
            XCTAssertEqual(CustomConnectionAddressParser.parse(raw), .failure(expected), raw)
        }
    }

    func testHostAddressParserRejectsIpv6ZoneAndControlCharacterSmuggling() {
        let invalidZoned: [(String, CustomAddressError)] = [
            ("fe80::1%", .invalidHost),
            ("[fe80::1%]", .invalidHost),
            ("fe80::1%eth0:9443", .unbracketedIpv6Port),
            ("[fe80::1%eth0:9443]:8080", .invalidHost),
            ("[fe80::1%a[b]:9443]", .invalidHost),
            ("fe80::1%eth0%25evil", .invalidHost),
            ("fe80::1%eth0\r\nHost: evil", .invalidHost),
            ("fe80::1%eth0/api", .invalidHost),
            ("fe80::1%eth0\u{0000}evil", .invalidHost),
            ("[fe80::1%eth0\u{001B}[31m]:9443", .invalidHost)
        ]
        for (raw, expected) in invalidZoned {
            XCTAssertEqual(CustomConnectionAddressParser.parse(raw), .failure(expected), raw)
        }
    }

    // MARK: - Moonlight RTSP & DER Edge Vectors

    func testMoonlightRtspCaseInsensitivePortsHighConnectDataAndMalformedInputs() throws {
        let upper = "RTSP/1.0 200 OK\r\nCSEQ: 7\r\nTransport: unicast;SERVER_PORT=48010;mode=play\r\n"
            + "X-SS-Connect-Data: 4270471497\r\nSession: SESS-42;timeout=60\r\n\r\n"
        let parsed = try XCTUnwrap(MoonlightRtspResponse.parse(upper))
        XCTAssertTrue(parsed.ok)
        XCTAssertEqual(parsed.cseq, 7)
        XCTAssertEqual(parsed.serverPort(), 48010)
        XCTAssertEqual(parsed.connectData(), 4_270_471_497)
        XCTAssertEqual(parsed.sessionId(), "SESS-42")

        let bareLf = "RTSP/1.0 200 OK\nCSeq: 2\nTransport: unicast;Server_Port=47998\nContent-length: 3\n\nabc"
        let lfParsed = try XCTUnwrap(MoonlightRtspResponse.parse(bareLf))
        XCTAssertEqual(lfParsed.serverPort(), 47998)
        XCTAssertEqual(lfParsed.contentLength(), 3)
        XCTAssertEqual(lfParsed.payload, "abc")

        XCTAssertNil(MoonlightRtspResponse.parse("HTTP/1.1 200 OK\r\n\r\n"))
        XCTAssertNil(MoonlightRtspResponse.parse(""))
        XCTAssertNil(MoonlightRtspResponse.parse("RTSP/1.0 200 OK\r\nTransport: unicast;server_port=0\r\n\r\n")?.serverPort())
        XCTAssertNil(MoonlightRtspResponse.parse("RTSP/1.0 200 OK\r\nTransport: unicast;server_port=65536\r\n\r\n")?.serverPort())
        XCTAssertNil(MoonlightRtspResponse.parse("RTSP/1.0 200 OK\r\nContent-length: -5\r\n\r\n")?.contentLength())
    }

    func testMoonlightDerRejectsTruncatedIndefiniteAndOversizedLengths() {
        // Indefinite length (0x80), 5-byte length (0x85), oversized length, empty BIT STRING.
        let badDers: [[UInt8]] = [
            [],
            [0x30],
            [0x30, 0x80, 0x00, 0x00],
            [0x30, 0x85, 0x01, 0x02, 0x03, 0x04, 0x05],
            [0x30, 0x84, 0xFF, 0xFF, 0xFF, 0xFF],
            [0x30, 0x08, 0x30, 0x00, 0x30, 0x00, 0x03, 0x00],
            [0xC0, 0x0C, 0xC0, 0x0C]
        ]
        for bytes in badDers {
            XCTAssertNil(MoonlightCertificate.signatureBytes(der: Data(bytes)))
        }
    }

    // MARK: - Protocol v6 / v7 / v8 Negative & Boundary Vectors

    func testProtocolV6V7V8NegativeAndBoundaryVectors() throws {
        // PacketCodec truncated headers.
        for len in 0 ..< (ProtocolConstants.headerSize + ProtocolConstants.authTagSize) {
            XCTAssertNil(PacketCodec.parse(Data(repeating: 0xAA, count: len)))
        }
        for len in 0 ..< ProtocolConstants.innerHeaderSize {
            XCTAssertNil(PacketCodec.parseInner(Data(repeating: 0xBB, count: len)))
            XCTAssertNil(PacketCodec.parseInnerInPlace(Data(repeating: 0xBB, count: len)))
        }

        // MediaCrypto + ReplayWindow UInt64.max boundary.
        var replay = ReplayWindow()
        XCTAssertTrue(replay.shouldAccept(UInt64.max - 1))
        replay.commit(UInt64.max - 1, nowUs: 1000)
        XCTAssertFalse(replay.shouldAccept(UInt64.max - 1))
        XCTAssertTrue(replay.shouldAccept(UInt64.max))
        replay.commit(UInt64.max, nowUs: 2000)
        XCTAssertFalse(replay.shouldAccept(UInt64.max))

        // Protocol7Wire text and clipboard boundaries.
        XCTAssertNil(Protocol7Wire.encodeText(seq: 1, text: ""))
        XCTAssertNil(Protocol7Wire.encodeText(seq: 1, text: "a\0b"))
        XCTAssertNotNil(Protocol7Wire.encodeText(seq: 1, text: String(repeating: "x", count: ProtocolConstants.textMaxUtf8Bytes)))
        XCTAssertNil(Protocol7Wire.encodeText(seq: 1, text: String(repeating: "x", count: ProtocolConstants.textMaxUtf8Bytes + 1)))
        XCTAssertTrue(Protocol7Wire.encodeClipboardChunks(transferId: 1, text: "").isEmpty)
        let maxClip = String(repeating: "a", count: ProtocolConstants.clipboardMaxTotalBytes)
        let overClip = String(repeating: "a", count: ProtocolConstants.clipboardMaxTotalBytes + 1)
        XCTAssertFalse(Protocol7Wire.encodeClipboardChunks(transferId: 1, text: maxClip).isEmpty)
        XCTAssertTrue(Protocol7Wire.encodeClipboardChunks(transferId: 1, text: overClip).isEmpty)

        // ScreenWire unknown kinds & malformed report counts.
        XCTAssertNil(ScreenWire.decodeInbound(Data([0x00, 0x01, 0x02, 0x03]), datagramBytes: 4))
        XCTAssertNil(ScreenWire.decodeInbound(Data([0xFF, 0x01, 0x02, 0x03]), datagramBytes: 4))
        var badReport = Data(count: ScreenMediaConstants.reportFixedBytes)
        badReport[0] = ScreenMessageKind.report.rawValue
        badReport[2] = UInt8(ScreenMediaConstants.maxTimingEntries + 1)
        XCTAssertNil(ScreenWire.decodeReport(badReport))

        // Protocol 8 forward-compatibility: unknown JSON fields decode cleanly.
        let futureJson = """
        {
          "epoch": 7,
          "protocolVersion": 8,
          "futureExperimentalFlag": true,
          "video": { "on": "self", "futureNested": [1, 2, 3] },
          "audio": { "route": "picture", "on": "self" }
        }
        """
        let state = try JSONDecoder().decode(ScreenStateResponse.self, from: Data(futureJson.utf8))
        XCTAssertEqual(state.epoch, 7)
        XCTAssertEqual(state.protocolVersion, 8)
    }
}
