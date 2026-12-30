// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Combine
import DishCore
import DishKernelProbes
import XCTest
@testable import DishEngine

/// The apply's watch on its own: the budget ends a run the host never
/// answered, and a run that ended stops its clock.
@MainActor
final class BindingApplyWatchTests: XCTestCase {

    private let ticker = ManualTicker()

    func testTheBudgetEndsARunTheHostNeverAnsweredAfterEightSeconds() {
        let watch = BindingApplyWatch(ticker: ticker)
        var heard: [ApplyEvent] = []
        watch.begin(sources: [], onEvent: { heard.append($0) })
        ticker.advance(by: 7.9)
        XCTAssertEqual(heard, [])
        ticker.advance(by: 0.1)
        XCTAssertEqual(heard, [.budgetSpent])
    }

    func testEndingARunStopsItsClock() {
        let watch = BindingApplyWatch(ticker: ticker)
        var heard: [ApplyEvent] = []
        watch.begin(sources: [], onEvent: { heard.append($0) })
        watch.end()
        ticker.advance(by: 60)
        XCTAssertEqual(heard, [])
    }

    func testTheSourcesWordsReachTheRun() {
        let watch = BindingApplyWatch(ticker: ticker)
        let words = PassthroughSubject<ApplyEvent, Never>()
        var heard: [ApplyEvent] = []
        watch.begin(sources: [words.eraseToAnyPublisher()], onEvent: { heard.append($0) })
        words.send(.hostConfirmed)
        watch.end()
        words.send(.hostRejected)
        XCTAssertEqual(heard, [.hostConfirmed], "an ended run hears nothing")
    }
}
