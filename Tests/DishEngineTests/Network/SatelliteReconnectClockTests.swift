// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishKernel
import DishKernelProbes
import DishTestSupport
import Foundation
import XCTest
@testable import DishEngine

/// MAC-19: Satellite reconnect backoff and telemetry countdowns track monotonic
/// uptime via `ClockPort.uptimeSeconds()`, so stepping the wall clock backward
/// an hour never stalls a retry countdown or throttle.
@MainActor
final class SatelliteReconnectClockTests: XCTestCase {

    private final class SteppingWallClock: ClockPort, @unchecked Sendable {
        private let lock = NSLock()
        private var wall: Date
        private var uptime: Double

        init(wall: Date = Date(timeIntervalSince1970: 1_750_000_000), uptime: Double = 500.0) {
            self.wall = wall
            self.uptime = uptime
        }

        func now() -> Date {
            lock.lock()
            defer { lock.unlock() }
            return wall
        }

        func uptimeSeconds() -> Double {
            lock.lock()
            defer { lock.unlock() }
            return uptime
        }

        func stepWallClock(by seconds: TimeInterval) {
            lock.lock()
            wall = wall.addingTimeInterval(seconds)
            lock.unlock()
        }

        func advanceMonotonic(by seconds: TimeInterval) {
            lock.lock()
            uptime += seconds
            lock.unlock()
        }
    }

    func testSteppingWallClockBackwardOneHourDoesNotStallRetryCountdownOrThrottle() {
        let clock = SteppingWallClock(uptime: 500.0)
        let ticker = ManualTicker()
        let defaults = makeDefaults()
        let store = ConnectionStore(defaults: defaults, keyStore: InMemoryKeyStore())
        let server = DiscoveredServer(name: "Den", ip: "192.0.2.90", machineId: "den-clk")
        store.remember(server)

        let wifi = WifiConnectionManager(store: store, clock: clock)
        let conn = wifi.pooledConnection(for: server)
        conn.parkStaleAwaitingRetry()

        let telemetry = HostTelemetryStore(wifi: wifi, ticker: ticker)

        // Arm attempt 1 retry (backoffDelayMs(1) = 1000 ms on monotonic uptime 500.0 s -> target 501_000 ms).
        wifi.reconnectScheduler.scheduleRetry(server.id)
        defer { wifi.reconnectScheduler.clearRetry(server.id) }
        let expectedDelayMs = Int64(backoffDelayMs(attempt: 1))
        XCTAssertEqual(wifi.retry[server.id]?.nextRetryAtMs, 500_000 + expectedDelayMs)

        telemetry.refresh()
        XCTAssertEqual(telemetry.state[server.id]?.retryInSeconds, Int((expectedDelayMs + 999) / 1000))

        // Step wall clock BACKWARD by 1 hour: monotonic countdown must be completely unaffected.
        clock.stepWallClock(by: -3600)
        telemetry.refresh()
        XCTAssertEqual(
            telemetry.state[server.id]?.retryInSeconds,
            Int((expectedDelayMs + 999) / 1000),
            "stepping wall clock back an hour must NOT inflate or stall the retry countdown"
        )

        // Advance monotonic uptime past the retry deadline while wall clock is still -1 hour.
        clock.advanceMonotonic(by: Double(expectedDelayMs) / 1000.0 + 0.5)
        telemetry.refresh()
        XCTAssertNil(
            telemetry.state[server.id]?.retryInSeconds,
            "once monotonic uptime passes the deadline, countdown clears immediately"
        )

        // autoReconnectAll also honors monotonic uptime (not wall clock) and attempts reconnect now.
        wifi.autoReconnectAll()
        XCTAssertEqual(conn.state, .linking, "autoReconnectAll must not stay throttled after wall clock stepped back")
    }
}
