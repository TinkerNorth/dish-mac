// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import XCTest
@testable import DishEngine

/// Pins the `PairingClient.classify` contract. Mirrors the
/// `unreachable-vs-auth` distinction that dish-android PR #43 introduced in
/// `SatelliteConnectionManager`. These cases are what stops a moved server
/// from trapping the user behind an unanswerable PIN prompt.
final class PairingClientClassifyTests: XCTestCase {

    func testSuccessRequiresOkAndFullHexSharedKey() {
        var r = PairResponse()
        r.ok = true
        r.sharedKey = String(repeating: "ab", count: 32)
        r.reachable = true
        XCTAssertEqual(PairingClient.classify(r), .success(sharedKeyHex: String(repeating: "ab", count: 32)))
    }

    func testOkWithMalformedSharedKeyIsNotSuccess() {
        // Path A rides the same 64-hex gate as the path-B poll: a short or
        // non-hex key must never be persisted as trust material.
        var short = PairResponse()
        short.ok = true
        short.sharedKey = "abcd"
        short.reachable = true
        XCTAssertEqual(PairingClient.classify(short), .authRequired)

        var nonHex = PairResponse()
        nonHex.ok = true
        nonHex.sharedKey = String(repeating: "zz", count: 32)
        nonHex.reachable = true
        XCTAssertEqual(PairingClient.classify(nonHex), .authRequired)
    }

    func testReachableButNotOkIsAuthRequired() {
        var r = PairResponse()
        r.ok = false
        r.reachable = true
        r.error = "bad pin"
        XCTAssertEqual(PairingClient.classify(r), .authRequired)
    }

    func testUnreachableSurfacesNetworkError() {
        var r = PairResponse()
        r.ok = false
        r.reachable = false
        r.error = "connect timeout"
        XCTAssertEqual(
            PairingClient.classify(r),
            .unreachable("connect timeout")
        )
    }

    func testUnreachableWithNoErrorFallsBackToDefaultMessage() {
        var r = PairResponse()
        r.ok = false
        r.reachable = false
        XCTAssertEqual(
            PairingClient.classify(r),
            .unreachable("Server unreachable")
        )
    }

    func testOkButMissingSharedKeyIsNotSuccess() {
        // Defensive: a server that says ok=true but forgets to send a key
        // should fall through to authRequired (since we did reach it), not
        // success. Otherwise we'd cache an empty string as the shared key
        // and silently break every subsequent reconnect.
        var r = PairResponse()
        r.ok = true
        r.sharedKey = nil
        r.reachable = true
        XCTAssertEqual(PairingClient.classify(r), .authRequired)
    }

    func testEmptySharedKeyIsNotSuccess() {
        var r = PairResponse()
        r.ok = true
        r.sharedKey = ""
        r.reachable = true
        XCTAssertEqual(PairingClient.classify(r), .authRequired)
    }

    // MARK: - Protocol-1 arms (G5 / G16)

    func testConflictStatusIsVersionMismatchEvenWhenReachable() {
        // 409 must win over the generic reachable→authRequired fallthrough:
        // popping a PIN prompt for a protocol skew traps the user in a dance
        // that can never succeed (contract §Versioning).
        var r = PairResponse()
        r.ok = false
        r.reachable = true
        r.httpStatus = 409
        r.error = "protocol version unsupported"
        XCTAssertEqual(PairingClient.classify(r), .versionMismatch(supported: 0, supportedMin: 0))
    }

    func testConflictCarriesTheSatellitesRangeWhenTheBodyHasIt() {
        var r = PairResponse()
        r.reachable = true
        r.httpStatus = 409
        r.supportedProtocol = 3
        r.supportedProtocolMin = 1
        XCTAssertEqual(PairingClient.classify(r), .versionMismatch(supported: 3, supportedMin: 1))
    }

    func testPendingResponseIsPendingApproval() {
        var r = PairResponse()
        r.ok = false
        r.pending = true
        r.reachable = true
        XCTAssertEqual(PairingClient.classify(r), .pendingApproval)
    }

    func testForbiddenPairingWindowClosedClassifiesTerminal() {
        var withBody = PairResponse()
        withBody.ok = false
        withBody.reachable = true
        withBody.httpStatus = 403
        withBody.error = ProtocolConstants.pairingWindowClosedError
        XCTAssertEqual(PairingClient.classify(withBody), .pairingWindowClosed)

        var emptyBody = PairResponse()
        emptyBody.httpStatus = 403
        XCTAssertEqual(PairingClient.classify(emptyBody), .pairingWindowClosed)
    }

    func testTooManyRequestsDistinguishesRateLimitedFromPinBurned() {
        var rateLimited = PairResponse()
        rateLimited.ok = false
        rateLimited.reachable = true
        rateLimited.httpStatus = 429
        rateLimited.error = ProtocolConstants.rateLimitedError
        rateLimited.retryAfterSec = 30
        XCTAssertEqual(PairingClient.classify(rateLimited), .rateLimited(retryAfterSec: 30))

        var pinBurned = PairResponse()
        pinBurned.ok = false
        pinBurned.reachable = true
        pinBurned.httpStatus = 429
        pinBurned.error = ProtocolConstants.pinBurnedError
        pinBurned.retryAfterSec = 60
        XCTAssertEqual(PairingClient.classify(pinBurned), .pinBurned(retryAfterSec: 60))

        var bare429 = PairResponse()
        bare429.httpStatus = 429
        XCTAssertEqual(PairingClient.classify(bare429), .rateLimited(retryAfterSec: 0))
    }

    func testSuccessWinsOverPendingFlag() {
        // A key in hand is a key in hand, whatever else the body says.
        var r = PairResponse()
        r.ok = true
        r.pending = true
        r.sharedKey = String(repeating: "ab", count: 32)
        r.reachable = true
        XCTAssertEqual(PairingClient.classify(r), .success(sharedKeyHex: String(repeating: "ab", count: 32)))
    }

    // MARK: - Path-B status poll, as the reducer reads it

    func testAStatusReplyCarriesItsWordAndKeyToTheReducer() {
        var response = PairStatusResponse()
        response.status = "approved"
        response.sharedKey = String(repeating: "ab", count: 32)
        response.reachable = true
        let reply = PairingClient.approvalReply(response)
        XCTAssertEqual(reply, ApprovalReply(reachable: true, status: "approved", sharedKey: String(repeating: "ab", count: 32)))
    }

    func testAnUnreadableStatusReplyIsUnreachable() {
        let reply = PairingClient.approvalReply(PairStatusResponse())
        XCTAssertFalse(reply.reachable)
        XCTAssertEqual(classifyApproval(reply, sawPending: true), .unreachable)
    }

    // MARK: - Client PIN shape

    func testGeneratedClientPinIsFourDigits() {
        var generator = SystemRandomNumberGenerator()
        for _ in 0 ..< 32 {
            let pin = PairingClient.generateClientPin(using: &generator)
            XCTAssertEqual(pin.count, 4)
            XCTAssertTrue(pin.allSatisfy(\.isNumber), "non-digit in client PIN \(pin)")
        }
    }

    // MARK: - Decoded responses default to reachable=false

    func testJsonDecodeDefaultsReachableToFalse() throws {
        // PairResponse Decodable omits `reachable` so a fresh server response
        // decodes to reachable=false. PairingClient.pair flips it to true
        // after a successful decode; if we ever drop that flip, every pair
        // response would silently classify as unreachable.
        let json = Data(#"{"ok":true,"sharedKey":"deadbeef"}"#.utf8)
        let r = try JSONDecoder().decode(PairResponse.self, from: json)
        XCTAssertTrue(r.ok)
        XCTAssertEqual(r.sharedKey, "deadbeef")
        XCTAssertFalse(r.reachable)
    }
}
