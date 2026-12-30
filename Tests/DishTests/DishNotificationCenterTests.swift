// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishKernelProbes
import XCTest
@testable import Dish

/// Coverage for `DishNotificationCenter`: post / dismiss flow, monotonic
/// ids, same-key replacement, queue cap, the severity-default duration
/// policy, and the auto-dismiss timers, moved by hand.
@MainActor
final class DishNotificationCenterTests: XCTestCase {

    private let ticker = ManualTicker()

    func testAddAssignsMonotonicIdsAndAppends() {
        let center = DishNotificationCenter(ticker: ticker)
        let firstId = center.add(severity: .info, title: "Hello")
        let secondId = center.add(severity: .info, title: "World")
        XCTAssertEqual(center.visible.count, 2)
        XCTAssertEqual(center.visible[0].title, "Hello")
        XCTAssertEqual(center.visible[1].title, "World")
        XCTAssertLessThan(firstId, secondId)
    }

    func testDismissByIdRemovesEntry() {
        let center = DishNotificationCenter(ticker: ticker)
        let id = center.add(severity: .error, title: "Boom")
        XCTAssertEqual(center.visible.count, 1)
        center.dismiss(id: id)
        XCTAssertTrue(center.visible.isEmpty)
    }

    func testSameKeyReplacementCollapsesToOne() {
        // Two posts with the same non-nil key must end up as a single
        // visible row (the newer one), never stacked. State-driven
        // emit sites ("wifi is off") rely on this.
        let center = DishNotificationCenter(ticker: ticker)
        center.add(severity: .warn, title: "Wifi is off", key: "wifi.state")
        center.add(severity: .warn, title: "Wifi is still off", key: "wifi.state")
        XCTAssertEqual(center.visible.count, 1)
        XCTAssertEqual(center.visible.first?.title, "Wifi is still off")
    }

    func testDifferentKeysCoexist() {
        let center = DishNotificationCenter(ticker: ticker)
        center.add(severity: .warn, title: "A", key: "a")
        center.add(severity: .warn, title: "B", key: "b")
        XCTAssertEqual(center.visible.count, 2)
    }

    func testNilKeyPostsDoNotDedup() {
        // Two banners without a key are independent posts even with
        // identical content: callers that don't supply a key opt out
        // of dedup explicitly.
        let center = DishNotificationCenter(ticker: ticker)
        center.add(severity: .info, title: "Duplicate")
        center.add(severity: .info, title: "Duplicate")
        XCTAssertEqual(center.visible.count, 2)
    }

    func testInfoDefaultsToShortDurationAndErrorToLong() {
        // The severity-default duration policy is the user-visible
        // difference between an INFO ping and a full ERROR banner;
        // assert the contract directly rather than waiting on a timer.
        let center = DishNotificationCenter(ticker: ticker)
        center.add(severity: .info, title: "i")
        center.add(severity: .error, title: "e")
        XCTAssertEqual(center.visible[0].durationMs, DishNotification.durationShort)
        XCTAssertEqual(center.visible[1].durationMs, DishNotification.durationLong)
    }

    func testABannerLeavesWhenItsDurationIsUpAndAPersistentOneStays() {
        let center = DishNotificationCenter(ticker: ticker)
        center.add(severity: .error, title: "Stay", durationMs: DishNotification.durationPersistent)
        center.add(severity: .info, title: "Go", durationMs: 3500)
        ticker.advance(by: 3.4)
        XCTAssertEqual(center.visible.map(\.title), ["Stay", "Go"])
        ticker.advance(by: 0.1)
        XCTAssertEqual(center.visible.map(\.title), ["Stay"])
        ticker.advance(by: 3600)
        XCTAssertEqual(center.visible.map(\.title), ["Stay"])
    }

    func testABannerThatIsReplacedOrDismissedTakesItsTimerWithIt() {
        let center = DishNotificationCenter(ticker: ticker)
        center.add(severity: .warn, title: "Wifi is off", key: "wifi.state")
        center.add(severity: .warn, title: "Wifi is still off", key: "wifi.state")
        XCTAssertEqual(ticker.activeCount, 1)
        center.dismissAll()
        XCTAssertEqual(ticker.activeCount, 0)
    }

    func testCapacityEvictsOldestWhenOverflowing() {
        // Six is the documented max. The seventh post must evict the
        // first; oldest-first eviction keeps the user looking at the
        // most-recent surface.
        let center = DishNotificationCenter(ticker: ticker)
        for i in 0 ..< 7 {
            center.add(severity: .info, title: "n\(i)")
        }
        XCTAssertEqual(center.visible.count, 6)
        XCTAssertEqual(center.visible.first?.title, "n1")
        XCTAssertEqual(center.visible.last?.title, "n6")
    }

    func testDismissAllClearsQueue() {
        let center = DishNotificationCenter(ticker: ticker)
        center.add(severity: .info, title: "a")
        center.add(severity: .warn, title: "b")
        center.dismissAll()
        XCTAssertTrue(center.visible.isEmpty)
    }
}
