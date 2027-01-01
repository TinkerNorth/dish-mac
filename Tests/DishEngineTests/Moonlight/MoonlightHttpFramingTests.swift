// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import XCTest
@testable import DishEngine

/// The text of one exchange, without a socket: the head the dish writes and
/// the three ways a host's body is framed, including strict payload-size bounds.
final class MoonlightHttpFramingTests: XCTestCase {

    func testTheRequestHeadNamesTheHostWithItsPortAndAsksForTheClose() {
        let request = MoonlightHttpRequest(host: "192.168.1.20", port: 47989, tls: false, pathAndQuery: "/serverinfo?uniqueid=u&uuid=n")
        let head = String(bytes: MoonlightHttpFraming.requestHead(request), encoding: .utf8)
        XCTAssertEqual(
            head,
            "GET /serverinfo?uniqueid=u&uuid=n HTTP/1.1\r\nHost: 192.168.1.20:47989\r\n"
                + "User-Agent: Dish/1.0\r\nAccept: */*\r\nConnection: close\r\n\r\n"
        )
        let scheme = MoonlightHttpRequest(host: "pc", port: 80, tls: false, pathAndQuery: "/")
        XCTAssertTrue(
            String(bytes: MoonlightHttpFraming.requestHead(scheme), encoding: .utf8)?.contains("Host: pc\r\n") ?? false,
            "the scheme default rides bare"
        )
        let ipv6 = MoonlightHttpRequest(host: "fd00::1", port: 47989, tls: false, pathAndQuery: "/")
        XCTAssertTrue(
            String(bytes: MoonlightHttpFraming.requestHead(ipv6), encoding: .utf8)?.contains("Host: [fd00::1]:47989\r\n") ?? false
        )
        let tlsDefault = MoonlightHttpRequest(host: "fd00::1", port: 443, tls: true, pathAndQuery: "/")
        XCTAssertTrue(
            String(bytes: MoonlightHttpFraming.requestHead(tlsDefault), encoding: .utf8)?.contains("Host: [fd00::1]\r\n") ?? false
        )
        let tlsPort80 = MoonlightHttpRequest(host: "pc", port: 80, tls: true, pathAndQuery: "/")
        XCTAssertTrue(
            String(bytes: MoonlightHttpFraming.requestHead(tlsPort80), encoding: .utf8)?.contains("Host: pc:80\r\n") ?? false
        )
    }

    func testTheHeadParsesInEitherLineEndingWithLowercaseNames() throws {
        let crlf = Data("HTTP/1.1 200 OK\r\nContent-Length: 5\r\nX-Thing: a b \r\n\r\nhello".utf8)
        let head = try XCTUnwrap(MoonlightHttpFraming.parseHead(crlf))
        XCTAssertEqual(head.status, 200)
        XCTAssertEqual(head.headers["content-length"], "5")
        XCTAssertEqual(head.headers["x-thing"], "a b")
        XCTAssertEqual(head.bodyStart, crlf.count - 5)
        let bare = try XCTUnwrap(MoonlightHttpFraming.parseHead(Data("HTTP/1.0 404 Not Found\nContent-Length: 0\n\n".utf8)))
        XCTAssertEqual(bare.status, 404)
        XCTAssertNil(MoonlightHttpFraming.parseHead(Data("HTTP/1.1 200 OK\r\nContent-Length".utf8)), "not ended yet")
        XCTAssertNil(MoonlightHttpFraming.parseHead(Data("RTSP/1.0 200 OK\r\n\r\n".utf8)), "not HTTP")
        XCTAssertNil(MoonlightHttpFraming.parseHead(Data("HTTP/1.1 999 Odd\r\n\r\n".utf8)))
        XCTAssertFalse(MoonlightHttpFraming.headOverflowed(Data(repeating: 0x41, count: 100)))
        XCTAssertTrue(MoonlightHttpFraming.headOverflowed(Data(repeating: 0x41, count: MoonlightHttpFraming.maxHeadBytes)))
    }

    func testFramingPrecedenceAndTheThreeBodies() {
        let chunkedHead = MoonlightHttpFraming.Head(
            status: 200,
            headers: ["transfer-encoding": "Chunked", "content-length": "99"],
            bodyStart: 0
        )
        XCTAssertEqual(MoonlightHttpFraming.framing(chunkedHead), .chunked, "chunked wins")
        XCTAssertEqual(
            MoonlightHttpFraming.framing(.init(status: 200, headers: ["content-length": "12"], bodyStart: 0)),
            .contentLength(12)
        )
        XCTAssertEqual(MoonlightHttpFraming.framing(.init(status: 200, headers: [:], bodyStart: 0)), .untilClose)
        XCTAssertEqual(MoonlightHttpFraming.bodyResult(.contentLength(5), from: Data("hel".utf8), closed: false), .incomplete)
        XCTAssertEqual(
            MoonlightHttpFraming.bodyResult(.contentLength(5), from: Data("hello!".utf8), closed: false),
            .complete(Data("hello".utf8))
        )
        XCTAssertEqual(
            MoonlightHttpFraming.bodyResult(.contentLength(5), from: Data("hel".utf8), closed: true),
            .failed(.malformed),
            "X-13: truncated Content-Length body must fail instead of counting as complete"
        )
        XCTAssertEqual(MoonlightHttpFraming.bodyResult(.untilClose, from: Data("abc".utf8), closed: false), .incomplete)
        XCTAssertEqual(
            MoonlightHttpFraming.bodyResult(.untilClose, from: Data("abc".utf8), closed: true),
            .complete(Data("abc".utf8))
        )
    }

    func testChunkedBodiesWithExtensionsAndCutsShort() {
        let whole = Data("5;ext=1\r\nhello\r\n6\r\n world\r\n0\r\n\r\n".utf8)
        XCTAssertEqual(MoonlightHttpFraming.decodeChunkedResult(whole, closed: false), .complete(Data("hello world".utf8)))
        let partial = Data("5\r\nhel".utf8)
        XCTAssertEqual(MoonlightHttpFraming.decodeChunkedResult(partial, closed: false), .incomplete)
        XCTAssertEqual(
            MoonlightHttpFraming.decodeChunkedResult(partial, closed: true),
            .failed(.malformed),
            "X-13: truncated chunk must fail instead of returning a partial body"
        )
        let missingTerminator = Data("5\r\nhello\r\n".utf8)
        XCTAssertEqual(MoonlightHttpFraming.decodeChunkedResult(missingTerminator, closed: false), .incomplete)
        XCTAssertEqual(
            MoonlightHttpFraming.decodeChunkedResult(missingTerminator, closed: true),
            .failed(.malformed),
            "X-13: chunked body closed before 0-length terminator must fail"
        )
        XCTAssertEqual(MoonlightHttpFraming.decodeChunkedResult(Data("zz\r\n".utf8), closed: false), .failed(.malformed))
        XCTAssertEqual(MoonlightHttpFraming.decodeChunkedResult(Data("5".utf8), closed: false), .incomplete)
    }

    func testRejectsOversizedContentLengthHostileChunkSizesAndUntilCloseOverflow() {
        let tooLargeLength = "\(MoonlightHttpFraming.maxBodyBytes + 1)"
        XCTAssertEqual(
            MoonlightHttpFraming.framing(.init(status: 200, headers: ["content-length": tooLargeLength], bodyStart: 0)),
            .invalid(.payloadTooLarge)
        )
        XCTAssertEqual(
            MoonlightHttpFraming.framing(.init(status: 200, headers: ["content-length": "99999999999999999999999"], bodyStart: 0)),
            .invalid(.payloadTooLarge)
        )
        XCTAssertEqual(
            MoonlightHttpFraming.framing(.init(status: 200, headers: ["content-length": "-10"], bodyStart: 0)),
            .invalid(.malformed)
        )
        XCTAssertEqual(
            MoonlightHttpFraming.decodeChunkedResult(Data("7FFFFFFF\r\nhello".utf8), closed: false),
            .failed(.payloadTooLarge),
            "Hostile chunk size 7FFFFFFF must be rejected immediately without unbounded buffering"
        )
        XCTAssertEqual(
            MoonlightHttpFraming.decodeChunkedResult(Data("FFFFFFFFFFFFFFFFF\r\n".utf8), closed: false),
            .failed(.payloadTooLarge)
        )
        let exactLimit = MoonlightHttpFraming.maxBodyBytes
        XCTAssertEqual(
            MoonlightHttpFraming.framing(.init(status: 200, headers: ["content-length": "\(exactLimit)"], bodyStart: 0)),
            .contentLength(exactLimit)
        )
        let overClose = Data(count: MoonlightHttpFraming.maxBodyBytes + 1)
        XCTAssertEqual(
            MoonlightHttpFraming.bodyResult(.untilClose, from: overClose, closed: false),
            .failed(.payloadTooLarge)
        )
    }

    /// What the exchange makes of everything received so far, the host still there and gone.
    func testTheReadingOfEveryStageOfAnAnswer() {
        let ok = "HTTP/1.1 200 OK\r\n"
        let whole = MoonlightHttpReply(status: 200, body: "hello")
        let table: [(received: String, open: MoonlightHttpReply?, closed: MoonlightHttpReply?)] = [
            ("", nil, nil),
            (ok + "Content-Length: 5\r\n", nil, nil),
            (ok + "Content-Length: 5\r\n\r\nhel", nil, .malformed),
            (ok + "Content-Length: 5\r\n\r\nhello", whole, whole),
            (ok + "\r\nhello", nil, whole),
            (ok + "Transfer-Encoding: chunked\r\n\r\n5\r\nhello\r\n0\r\n\r\n", whole, whole),
            (ok + "Transfer-Encoding: chunked\r\n\r\n5\r\nhello\r\n", nil, .malformed),
            (ok + "Transfer-Encoding: chunked\r\n\r\nxyz\r\n", .malformed, .malformed),
            (ok + "Content-Length: \(MoonlightHttpFraming.maxBodyBytes + 1)\r\n\r\n", .payloadTooLarge, .payloadTooLarge),
            (String(repeating: "h", count: MoonlightHttpFraming.maxHeadBytes), .payloadTooLarge, .payloadTooLarge)
        ]
        for row in table {
            for (closed, expected) in [(false, row.open), (true, row.closed)] {
                let reading = MoonlightHttpFraming.reading(Data(row.received.utf8), closed: closed)
                var reply: MoonlightHttpReply?
                if case let .done(read) = reading {
                    reply = read
                }
                XCTAssertEqual(reply, expected, "closed: \(closed), after \(row.received.prefix(60))")
            }
        }
    }

    /// X-13: a half-downloaded PNG cover whose HTTP reply was truncated fails framing
    /// and is reported as `.unavailable` instead of being cached forever.
    @MainActor
    func testTruncatedCoverReplyIsRejectedAsUnavailable() async {
        let pngHeader = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00, 0x00])
        var truncated = Data("HTTP/1.1 200 OK\r\nContent-Length: 500\r\n\r\n".utf8)
        truncated.append(pngHeader)
        guard case let .done(reply) = MoonlightHttpFraming.reading(truncated, closed: true) else {
            XCTFail("expected truncated reply to finish with failure")
            return
        }
        XCTAssertEqual(reply, .malformed)
        XCTAssertFalse(reply.ok)

        let defaults = UserDefaults(suiteName: "dish.test.\(UUID().uuidString)") ?? .standard
        let store = MoonlightHostStore(defaults: defaults)
        let host = MoonlightHost(name: "Den", address: "192.0.2.50", uniqueId: "den-art")
        let gateway = ScriptedMoonlightGateway()
        gateway.answerSecure("/appasset", reply)
        let manager = MoonlightConnectionManager(store: store, gateway: gateway, identity: nil, edges: FakeMoonlightEdges())
        let fetched = await manager.fetchAppAsset(host, appId: "42")
        XCTAssertEqual(fetched, .unavailable)
    }
}
