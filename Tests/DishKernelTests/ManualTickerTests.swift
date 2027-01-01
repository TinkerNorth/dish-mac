// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishKernelProbes
import DishTestSupport
import XCTest

/// The test ticker keeps the real one's promises on a clock only the test moves.
@MainActor
final class ManualTickerTests: XCTestCase {

    private let ticker = ManualTicker()

    func testASleepLastsUntilTheTickerReachesItsTime() async {
        var awake = false
        let sleeper = Task {
            await ticker.sleep(seconds: 5)
            awake = true
        }
        let asleep = await waitUntil { ticker.activeCount == 1 }
        XCTAssertTrue(asleep, "the sleeper waits on this ticker, not on real time")
        ticker.advance(by: 4.9)
        XCTAssertEqual(ticker.activeCount, 1)
        XCTAssertFalse(awake)
        ticker.advance(by: 0.1)
        await sleeper.value
        XCTAssertTrue(awake)
    }

    func testASleepEndsAtOnceWhenItsTaskIsCancelled() async {
        let sleeper = Task { await ticker.sleep(seconds: 5) }
        let asleep = await waitUntil { ticker.activeCount == 1 }
        XCTAssertTrue(asleep)
        sleeper.cancel()
        await sleeper.value
        XCTAssertEqual(ticker.activeCount, 0)
    }

    func testARepeatFiresAfterItsDelayThenEveryIntervalAndADroppedHandleNever() {
        var beats = 0
        var dropped = 0
        let kept = ticker.scheduleRepeating(after: 1, every: 30) { beats += 1 }
        _ = ticker.scheduleOnce(after: 1) { dropped += 1 }
        ticker.advance(by: 1)
        XCTAssertEqual(beats, 1)
        ticker.advance(by: 29.9)
        XCTAssertEqual(beats, 1)
        ticker.advance(by: 0.1)
        XCTAssertEqual(beats, 2)
        kept.cancel()
        ticker.advance(by: 60)
        XCTAssertEqual(beats, 2)
        XCTAssertEqual(dropped, 0, "nobody holds its handle, so it is cancelled, as on the real ticker")
    }
}
