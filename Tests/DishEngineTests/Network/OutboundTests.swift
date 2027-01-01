// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Network
import XCTest
@testable import DishEngine

/// What each door lets a request do. The proxy, the budget and the cookies are settled in the
/// configuration, so they hold for every host and every byte, whoever asks.
final class OutboundTests: XCTestCase {

    func testASatelliteIsReachedStraightPinnedAndWithinOneBudget() {
        let session = Outbound.satelliteSession(budget: 2, pins: { _, _ in true })
        defer { session.invalidateAndCancel() }
        let configuration = session.configuration
        XCTAssertEqual(configuration.connectionProxyDictionary?.count, 0, "none; nil would be this Mac's own")
        XCTAssertEqual(configuration.timeoutIntervalForResource, 2, "the connect, the handshake and a trickle included")
        XCTAssertEqual(configuration.timeoutIntervalForRequest, 2)
        XCTAssertTrue(session.delegate is TofuPinningDelegate)
    }

    /// None at all would be this Mac's own.
    func testAHostsOwnSocketHasAProxyThatServesNobody() {
        XCTAssertEqual(Outbound.straight.proxyConfigurations.map(\.matchDomains), [["host.invalid"]])
    }

    /// A context of its own per connection would be one policy more for macOS to hold each time.
    func testEveryHostsSocketIsInOneContext() {
        XCTAssertTrue(Outbound.straight === Outbound.straight)
    }

    func testTheInternetIsAskedThroughTheMacsProxyAndToldNothingOfThePerson() {
        let session = Outbound.internetSession()
        defer { session.invalidateAndCancel() }
        let configuration = session.configuration
        XCTAssertNil(configuration.connectionProxyDictionary, "the one this Mac uses")
        XCTAssertFalse(configuration.httpShouldSetCookies)
        XCTAssertEqual(configuration.httpCookieAcceptPolicy, .never, "github.com sets one that lasts a year")
        XCTAssertEqual(configuration.requestCachePolicy, .reloadIgnoringLocalCacheData)
        XCTAssertEqual(configuration.httpAdditionalHeaders?["Accept-Language"] as? String, "*", "not the person's languages")
    }

    func testACheckCannotHangForDays() {
        let configuration = Outbound.internetSession().configuration
        XCTAssertEqual(configuration.timeoutIntervalForRequest, 15, "an idle gap")
        XCTAssertEqual(configuration.timeoutIntervalForResource, 60, "and the whole transfer, a trickle included")
    }
}
