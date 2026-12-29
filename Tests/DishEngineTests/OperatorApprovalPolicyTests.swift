// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.
//
// End-to-end Path B HTTP 403 (`pairingWindowClosed`) and HTTP 429
// (`rateLimited`) handling against FakeSatellite: polling stops immediately,
// the attempt moves to the exact terminal phase, and Path A PIN entry stays
// usable beside it.

import Combine
import DishCore
import XCTest
@testable import DishEngine

@MainActor
final class OperatorApprovalPolicyTests: XCTestCase {

    private var satellite: FakeSatellite!
    private var ports: FakeSatellite.Ports!
    private var defaults: UserDefaults!
    private var defaultsName: String!
    private var store: ConnectionStore!
    private var manager: WifiConnectionManager!
    private var events: [ConnectionEvent] = []
    private var bag = Set<AnyCancellable>()

    private static let fastPolling = WifiConnectionManager.ApprovalPolling(intervalMs: 40, timeoutMs: 20000)

    override func setUp() async throws {
        try await super.setUp()
        satellite = try FakeSatellite()
        ports = try satellite.start()
        try satellite.requireHTTPSTransport()
        defaultsName = "dish.test.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: defaultsName)
        store = ConnectionStore(defaults: defaults, keyStore: InMemoryKeyStore())
        manager = WifiConnectionManager(store: store, approvalPolling: Self.fastPolling)
        events = []
        manager.events
            .sink { [weak self] event in self?.events.append(event) }
            .store(in: &bag)
    }

    override func tearDown() async throws {
        for id in manager.connections.keys {
            manager.disconnect(id: id)
        }
        satellite.stop()
        defaults.removePersistentDomain(forName: defaultsName)
        bag.removeAll()
        try await super.tearDown()
    }

    private var server: DiscoveredServer {
        DiscoveredServer(
            name: "Fake",
            ip: "127.0.0.1",
            udpPort: Int(ports.udp),
            pairPort: Int(ports.rest),
            httpPort: Int(ports.rest),
            machineId: satellite.machineId
        )
    }

    private var id: String {
        server.id
    }

    private var attempt: PairingAttempt? {
        manager.pairingAttempts.state[id]
    }

    private var pairingFailures: [ConnectionFailure] {
        events.compactMap {
            if case let .pairingFailed(serverId, failure) = $0, serverId == id {
                return failure
            }
            return nil
        }
    }

    private func waitUntil(timeout: TimeInterval = 5, _ predicate: () -> Bool) async -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if predicate() {
                return true
            }
            try? await Task.sleep(nanoseconds: 20_000_000)
        }
        return predicate()
    }

    func testPairingWindowClosedStopsWithoutPollingAndLeavesPathAUsable() async {
        satellite.pairingWindowClosed = true
        manager.pairWithClientPin(server, clientPin: "4081")

        let closed = await waitUntil { self.attempt?.phase == .pairingWindowClosed }
        XCTAssertTrue(closed, "HTTP 403 pairingWindowClosed must move phase to .pairingWindowClosed")
        XCTAssertNil(manager.approvalPolls[id], "must not keep an active poll task")
        XCTAssertEqual(pairingFailures, [.pairingWindowClosed])
        XCTAssertEqual(manager.get(id)?.state, .idle)

        // Confirm zero status polls ever fire even after several poll intervals.
        try? await Task.sleep(nanoseconds: 200_000_000)
        XCTAssertEqual(satellite.pairStatusPolls, 0, "must never poll /api/pair/status after HTTP 403")

        // Path A typed PIN still succeeds right beside the closed Path B state.
        manager.pairWithPin(server, pin: satellite.operatorPin)
        let live = await waitUntil { self.manager.get(self.id)?.state == .live }
        XCTAssertTrue(live, "Path A operator PIN must remain usable after Path B 403")
        XCTAssertEqual(store.sharedKey(for: id), satellite.pairingKeyHex)
    }

    func testRateLimitedStopsWithoutPollingAndPreservesRetryAfterSec() async {
        satellite.rateLimitRetryAfterSec = 30
        manager.pairWithClientPin(server, clientPin: "5192")

        let limited = await waitUntil { self.attempt?.phase == .rateLimited(retryAfterSec: 30) }
        XCTAssertTrue(limited, "HTTP 429 rateLimited must move phase to .rateLimited(retryAfterSec: 30)")
        XCTAssertNil(manager.approvalPolls[id], "must not keep an active poll task")
        XCTAssertEqual(pairingFailures, [.pairingRateLimited(retryAfterSec: 30)])
        XCTAssertEqual(manager.get(id)?.state, .idle)

        try? await Task.sleep(nanoseconds: 200_000_000)
        XCTAssertEqual(satellite.pairStatusPolls, 0, "must never poll /api/pair/status after HTTP 429")
    }

    func testStatusPoll429TerminatesPollingImmediately() async {
        satellite.pairStatusForcedError = (status: 429, error: "rateLimited", retryAfterSec: 15)
        manager.pairWithClientPin(server, clientPin: "6203")

        let limited = await waitUntil { self.attempt?.phase == .rateLimited(retryAfterSec: 15) }
        XCTAssertTrue(limited, "HTTP 429 on /api/pair/status must terminate polling immediately")
        XCTAssertNil(manager.approvalPolls[id])
        XCTAssertEqual(pairingFailures, [.pairingRateLimited(retryAfterSec: 15)])

        let countAtStop = satellite.pairStatusPolls
        try? await Task.sleep(nanoseconds: 200_000_000)
        XCTAssertEqual(satellite.pairStatusPolls, countAtStop, "no polls may continue after terminal 429")
    }

    func testStatusPoll403TerminatesPollingImmediately() async {
        satellite.pairStatusForcedError = (status: 403, error: "pairingWindowClosed", retryAfterSec: nil)
        manager.pairWithClientPin(server, clientPin: "7314")

        let closed = await waitUntil { self.attempt?.phase == .pairingWindowClosed }
        XCTAssertTrue(closed, "HTTP 403 on /api/pair/status must terminate polling immediately")
        XCTAssertNil(manager.approvalPolls[id])
        XCTAssertEqual(pairingFailures, [.pairingWindowClosed])

        let countAtStop = satellite.pairStatusPolls
        try? await Task.sleep(nanoseconds: 200_000_000)
        XCTAssertEqual(satellite.pairStatusPolls, countAtStop, "no polls may continue after terminal 403")
    }
}
