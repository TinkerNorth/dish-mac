// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishKernelProbes
import XCTest
@testable import DishEngine

/// The wait for the person at the PC to approve this Mac.
@MainActor
final class SatellitePairingCoordinatorTests: XCTestCase {

    private let desk = DiscoveredServer(name: "Desk", ip: "10.0.0.5", machineId: "desk")
    private var suite: String!
    private var defaults: UserDefaults!

    override func setUp() async throws {
        try await super.setUp()
        suite = "dish.test.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suite)
    }

    override func tearDown() async throws {
        defaults.removePersistentDomain(forName: suite)
        try await super.tearDown()
    }

    /// Two minutes by the clock: a PC that went away costs every question its whole budget, and that
    /// is time the person waits.
    func testAPcThatStopsAnsweringEndsTheWaitWhenItsTimeIsUp() async {
        let clock = ManualClock()
        let transport = StubHTTPTransport { request in
            guard request.url?.path == "/api/pair/status" else {
                return StubHTTPTransport.json(200, #"{"ok":false,"pending":true}"#, for: request)
            }
            clock.advance(by: Outbound.hostBudget)
            throw URLError(.timedOut)
        }
        let manager = WifiConnectionManager(
            store: ConnectionStore(defaults: defaults, keyStore: InMemoryKeyStore()),
            approvalPolling: SatelliteApprovalPolling(intervalMs: 1, timeoutMs: 120_000, clock: clock)
        )
        manager.pairing = PairingClient(transport: transport)
        let timedOut = expectation(description: "the wait ended")
        let watch = manager.pairingAttempts.statePublisher
            .first { $0[self.desk.id]?.phase == .timedOut }
            .sink { _ in timedOut.fulfill() }
        manager.pairWithClientPin(desk, clientPin: "4081")
        await fulfillment(of: [timedOut], timeout: 5)
        watch.cancel()
        XCTAssertEqual(transport.recorded.filter { $0.url?.path == "/api/pair/status" }.count, 24, "24 times five seconds")
    }
}
