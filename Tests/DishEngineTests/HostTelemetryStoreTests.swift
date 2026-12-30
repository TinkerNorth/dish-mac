// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishKernelProbes
import XCTest
@testable import DishEngine

/// The per-host figures' poll: every second while a retry counts down, and
/// no timer at all once nothing does.
@MainActor
final class HostTelemetryStoreTests: XCTestCase {

    private let ticker = ManualTicker()

    func testARetryCountdownIsReadAgainEverySecondUntilNoneIsLeft() throws {
        let suite = "dish.test.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let wifi = WifiConnectionManager(store: ConnectionStore(defaults: defaults, keyStore: InMemoryKeyStore()))
        let store = HostTelemetryStore(wifi: wifi, ticker: ticker)
        let server = DiscoveredServer(name: "Den", ip: "10.0.0.5", machineId: "den")
        let conn = WifiConnection(id: server.id, server: server)
        conn.markConnecting()
        wifi.retry[server.id] = SatelliteRetryState(attempt: 1, nextRetryAtMs: WifiConnectionManager.nowMs() + 60000)
        wifi.register(conn)
        XCTAssertNotNil(store.state[server.id]?.retryInSeconds)

        wifi.retry[server.id] = nil
        ticker.advance(by: 0.9)
        XCTAssertNotNil(store.state[server.id]?.retryInSeconds, "the change was not announced")
        ticker.advance(by: 0.1)
        XCTAssertNil(store.state[server.id])
        XCTAssertEqual(ticker.activeCount, 0)
    }
}
