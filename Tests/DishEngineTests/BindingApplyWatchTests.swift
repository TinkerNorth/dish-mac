// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Combine
import DishCore
import XCTest
@testable import DishEngine

/// The apply's watch on its own: the budget ends a run the host never
/// answered, and a run that ended stops its clock.
@MainActor
final class BindingApplyWatchTests: XCTestCase {

    func testTheBudgetEndsARunTheHostNeverAnswered() async {
        let watch = BindingApplyWatch(budgetNs: 50_000_000)
        var heard: [ApplyEvent] = []
        watch.begin(sources: [], onEvent: { heard.append($0) })
        try? await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertEqual(heard, [.budgetSpent])
    }

    func testEndingARunStopsItsClock() async {
        let watch = BindingApplyWatch(budgetNs: 50_000_000)
        var heard: [ApplyEvent] = []
        watch.begin(sources: [], onEvent: { heard.append($0) })
        watch.end()
        try? await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertEqual(heard, [])
    }

    func testTheSourcesWordsReachTheRun() {
        let watch = BindingApplyWatch(budgetNs: 5_000_000_000)
        let words = PassthroughSubject<ApplyEvent, Never>()
        var heard: [ApplyEvent] = []
        watch.begin(sources: [words.eraseToAnyPublisher()], onEvent: { heard.append($0) })
        words.send(.hostConfirmed)
        watch.end()
        words.send(.hostRejected)
        XCTAssertEqual(heard, [.hostConfirmed], "an ended run hears nothing")
    }
}
