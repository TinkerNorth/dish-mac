// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishKernelProbes
import XCTest
@testable import DishEngine

/// The input paths' and the feedback bench's clock, over the app's ticker:
/// their callers think in milliseconds and keep no handle to a one-shot.
@MainActor
final class LiveInputPathSchedulerTests: XCTestCase {

    private let ticker = ManualTicker()

    func testOneShotsNobodyHoldsStillRunOnceEachWhenDue() {
        let scheduler = LiveInputPathScheduler(ticker: ticker)
        var ran: [Int] = []
        for ms in [1050, 100, 400] {
            scheduler.after(ms: ms) { ran.append(ms) }
        }
        ticker.advance(by: 0.099)
        XCTAssertEqual(ran, [])
        ticker.advance(by: 0.001)
        XCTAssertEqual(ran, [100])
        ticker.advance(by: 2)
        XCTAssertEqual(ran, [100, 400, 1050])
        XCTAssertEqual(ticker.activeCount, 0)
    }

    func testARepeatRunsEveryIntervalUntilItIsCancelled() {
        var drained = 0
        let drain = LiveInputPathScheduler(ticker: ticker).every(ms: 100) { drained += 1 }
        ticker.advance(by: 0.35)
        XCTAssertEqual(drained, 3)
        drain.cancel()
        ticker.advance(by: 1)
        XCTAssertEqual(drained, 3)
    }
}
