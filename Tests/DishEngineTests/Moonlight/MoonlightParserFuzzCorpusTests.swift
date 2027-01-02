// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishTestSupport
import Foundation
import XCTest
@testable import DishEngine

/// Deterministic fuzz-corpus regression and cross-client golden vectors for
/// `MoonlightHttpFraming`, `MoonlightCertificateMint` ASN.1 Y2050 timestamps,
/// `LANDiscovery.parseBeacon`, `AnnexBParser`, and `SpsVuiValidator`.
final class MoonlightParserFuzzCorpusTests: XCTestCase {

    // MARK: - Golden Vectors: HTTP/1.1 Framing & ASN.1 Y2050 GeneralizedTime

    func testMoonlightHttpGoldenBoundariesRejectOversizedTruncatedAndMalformed() {
        // Missing Content-Length past maxBodyBytes fails payloadTooLarge.
        let head = Data("HTTP/1.1 200 OK\r\n\r\n".utf8)
        let tooLarge = head + Data(repeating: 0x41, count: MoonlightHttpFraming.maxBodyBytes + 1)
        XCTAssertEqual(doneReply(tooLarge, closed: true), .payloadTooLarge)

        // Truncated Content-Length body on EOF fails malformed (not silent partial success).
        let truncLen = Data("HTTP/1.1 200 OK\r\nContent-Length: 100\r\n\r\nshort".utf8)
        XCTAssertEqual(doneReply(truncLen, closed: true), .malformed)

        // Truncated chunked body without terminal 0-chunk fails malformed.
        let truncChunk = Data("HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n5\r\nhello\r\n".utf8)
        XCTAssertEqual(doneReply(truncChunk, closed: true), .malformed)

        // Chunk size integer overflow fails payloadTooLarge.
        let overflowChunk = Data("HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\nffffffffffffffff\r\n".utf8)
        XCTAssertEqual(doneReply(overflowChunk, closed: false), .payloadTooLarge)

        // Head exceeding maxHeadBytes without CRLFCRLF fails payloadTooLarge.
        let hugeHead = Data(repeating: 0x48, count: MoonlightHttpFraming.maxHeadBytes)
        XCTAssertEqual(doneReply(hugeHead, closed: false), .payloadTooLarge)
    }

    private func doneReply(_ data: Data, closed: Bool) -> MoonlightHttpReply? {
        guard case let .done(reply) = MoonlightHttpFraming.reading(data, closed: closed) else {
            return nil
        }
        return reply
    }

    func testMoonlightAsn1Y2049UtcTimeAndY2050GeneralizedTimeGoldenVectors() throws {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: 0))

        let y2049 = try XCTUnwrap(cal.date(from: DateComponents(year: 2049, month: 12, day: 31, hour: 23, minute: 59, second: 59)))
        let utc = MoonlightCertificateMint.asn1Time(y2049)
        XCTAssertEqual(utc.first, 0x17, "RFC 5280: 2049 must encode as UTCTime (0x17)")
        XCTAssertEqual(String(data: utc.dropFirst(2), encoding: .ascii), "491231235959Z")

        let y2050 = try XCTUnwrap(cal.date(from: DateComponents(year: 2050, month: 1, day: 1, hour: 0, minute: 0, second: 0)))
        let gen = MoonlightCertificateMint.asn1Time(y2050)
        XCTAssertEqual(gen.first, 0x18, "RFC 5280: 2050+ must encode as GeneralizedTime (0x18)")
        XCTAssertEqual(String(data: gen.dropFirst(2), encoding: .ascii), "20500101000000Z")

        // Self-pointer bytes (mDNS 0xC0 0x0C) must never crash ASN.1 length/tag helpers or DER parsing.
        let loopBytes = Data([0xC0, 0x0C, 0xC0, 0x0C, 0x00, 0x00])
        XCTAssertNil(MoonlightCertificate.signatureBytes(der: loopBytes))
    }

    // MARK: - 5,000 Deterministic Mutations Per Engine Parser

    func testMoonlightHttpFramingFiveThousandMutationsNeverCrash() {
        let seeds = [
            "HTTP/1.1 200 OK\r\nContent-Length: 4\r\n\r\ntest",
            "HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n4\r\ntest\r\n0\r\n\r\n",
            "HTTP/1.1 404 Not Found\nContent-Length: 0\n\n",
            "HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n10;ext=1\r\nabc"
        ].map { Data($0.utf8) }
        var gen = PropGen(seed: PropGen.defaultSeed() ^ 0x4779_0001)
        for _ in 0 ..< 5000 {
            let mutated = gen.mutate(gen.pick(from: seeds), maxBytes: 512)
            _ = MoonlightHttpFraming.reading(mutated, closed: gen.nextBool())
        }
    }

    func testLanBeaconAndAnnexBFiveThousandMutationsNeverCrash() {
        let beaconSeeds = [
            #"{"dish_satellite":true,"name":"Den","udp_port":9876,"pair_port":9443,"http_port":9443,"machine_id":"m1"}"#,
            #"{"dish_satellite":true,"name":"   ","udp_port":0}"#,
            #"{"dish_satellite":false}"#
        ].map { Data($0.utf8) }
        let annexSeeds: [Data] = [
            Data([0x00, 0x00, 0x00, 0x01, 0x67, 0x42, 0x00, 0x1E, 0x00, 0x00, 0x01, 0x68, 0xCE, 0x3C, 0x80]),
            Data([0x00, 0x00, 0x01, 0x40, 0x01, 0x0C, 0x01, 0xFF, 0x00, 0x00, 0x01, 0x42, 0x01, 0x01]),
            Data([0x00, 0x00, 0x03, 0x01, 0x00, 0x00, 0x01, 0x65, 0x88, 0x84])
        ]
        var gen = PropGen(seed: PropGen.defaultSeed() ^ 0x4779_0002)
        for _ in 0 ..< 5000 {
            let beaconData = gen.mutate(gen.pick(from: beaconSeeds), maxBytes: 256)
            _ = LANDiscovery.parseBeacon(json: String(bytes: beaconData, encoding: .utf8) ?? "", ip: "127.0.0.1")

            let annexData = gen.mutate(gen.pick(from: annexSeeds), maxBytes: 256)
            let codec: ScreenVideoCodec = gen.nextBool() ? .h264 : .hevc
            let parsed = AnnexBParser.parse(annexData, codec: codec)
            for sps in parsed.sps {
                _ = SpsVuiValidator.nalToRbsp(sps)
            }
        }
    }
}
