// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishKernel
import XCTest

@MainActor
final class TimerTickerTests: XCTestCase {

    func testScheduleOnceFiresAndDroppedHandleCancelsOnDeinit() async {
        let ticker = TimerTicker()
        var fired = 0
        var droppedFired = 0
        let kept = ticker.scheduleOnce(after: 0.02) { fired += 1 }
        _ = ticker.scheduleOnce(after: 0.01) { droppedFired += 1 }
        await ticker.sleep(seconds: 0.08)
        kept.cancel()
        XCTAssertEqual(fired, 1)
        XCTAssertEqual(droppedFired, 0, "dropping a TickerHandle must cancel its DispatchSourceTimer on deinit")
    }

    func testSleepExitsPromptlyOnTaskCancellation() async {
        let ticker = TimerTicker()
        let start = ContinuousClock.now
        let task = Task { @MainActor in
            await ticker.sleep(seconds: 10.0)
        }
        task.cancel()
        await task.value
        XCTAssertLessThan(start.duration(to: .now), .seconds(1))
    }
}
