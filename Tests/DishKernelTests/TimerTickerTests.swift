// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import XCTest
@testable import DishKernel

/// The real ticker on the real main queue: each test waits on an expectation, and what must not
/// have happened by then follows from the order of two timers, not from a guess at how long to wait.
@MainActor
final class TimerTickerTests: XCTestCase {

    private let ticker = TimerTicker()

    func testAKeptOneShotFiresAndADroppedHandleCancelsItsTimer() async {
        let fired = expectation(description: "the kept one-shot fired")
        var droppedFired = 0
        _ = ticker.scheduleOnce(after: 0.01) { droppedFired += 1 }
        let kept = ticker.scheduleOnce(after: 0.02) { fired.fulfill() }
        await fulfillment(of: [fired], timeout: 5)
        kept.cancel()
        XCTAssertEqual(droppedFired, 0, "dropping a TickerHandle must cancel its DispatchSourceTimer on deinit")
    }

    func testARepeatFirstFiresAfterItsDelayNotAfterItsInterval() async {
        let between = expectation(description: "a one-shot due after the delay and before the interval fired")
        var beats = 0
        let repeating = ticker.scheduleRepeating(after: 0.01, every: 0.8) { beats += 1 }
        let oneShot = ticker.scheduleOnce(after: 0.2) { between.fulfill() }
        await fulfillment(of: [between], timeout: 5)
        XCTAssertGreaterThan(beats, 0)
        repeating.cancel()
        oneShot.cancel()
    }

    func testAOneShotSlipsATenthOfItsDelayAndFiftyMillisecondsAtMost() {
        XCTAssertEqual([5, 20, 300, 1200, 8000].map(oneShotLeewayMs(delayMs:)), [1, 2, 30, 50, 50])
    }

    func testASleepEndsWhenItsTaskIsCancelled() async {
        let ended = expectation(description: "the sleep ended long before its hour")
        let sleeper = Task {
            await ticker.sleep(seconds: 3600)
            ended.fulfill()
        }
        sleeper.cancel()
        await fulfillment(of: [ended], timeout: 5)
    }
}
