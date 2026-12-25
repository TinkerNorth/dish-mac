// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.
//
// Regression tests for the concurrent Path A (typed PIN) + Path B (operator
// approval) protocol v5 -> v4 pairing race: both requests capture the
// connection's offered version before flight so whichever 409 lands second
// still retries at the lowered offer instead of tripping a terminal
// versionMismatch.

import Combine
import DishCore
import XCTest
@testable import DishEngine

@MainActor
final class ConcurrentPairingNegotiationTests: XCTestCase {

    private var satellite: FakeSatellite!
    private var ports: FakeSatellite.Ports!
    private var defaults: UserDefaults!
    private var defaultsName: String!
    private var store: ConnectionStore!
    private var manager: WifiConnectionManager!
    private var events: [ConnectionEvent] = []
    private var bag = Set<AnyCancellable>()

    private static let fastPolling = WifiConnectionManager.ApprovalPolling(intervalMs: 50, timeoutMs: 20000)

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
        manager.events.sink { [weak self] event in self?.events.append(event) }.store(in: &bag)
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

    private var failures: [ConnectionFailure] {
        events.compactMap {
            switch $0 {
            case let .failure(failure), let .pairingFailed(_, failure): failure
            case .pairingRequired: nil
            }
        }
    }

    private func waitUntil(timeout: TimeInterval = 8, _ predicate: () -> Bool) async -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if predicate() {
                return true
            }
            try? await Task.sleep(nanoseconds: 25_000_000)
        }
        return predicate()
    }

    // MARK: - Unit guard on settleOffer

    func testSettleOfferAllowsStaleSibling409ToRetryWithoutRaisingOrFailing() {
        let current = ProtocolConstants.protocolVersion
        let conn = WifiConnection(id: server.id, server: server)
        XCTAssertEqual(conn.offeredProtocolVersion, current)

        let first = manager.settleOffer(conn, offered: current, supported: 4, supportedMin: 1)
        XCTAssertEqual(first, .retryLower)
        XCTAssertEqual(conn.offeredProtocolVersion, 4)

        let sibling = manager.settleOffer(conn, offered: current, supported: 4, supportedMin: 1)
        XCTAssertEqual(sibling, .retryLower, "a sibling that offered \(current) before the lower must retry at 4")
        XCTAssertEqual(conn.offeredProtocolVersion, 4)

        conn.setOfferedProtocolVersion(3)
        let stalerSibling = manager.settleOffer(conn, offered: current, supported: 4, supportedMin: 1)
        XCTAssertEqual(stalerSibling, .retryLower)
        XCTAssertEqual(conn.offeredProtocolVersion, 3, "a stale 409 must never raise a lower offer back up")

        let repeated = manager.settleOffer(conn, offered: 4, supported: 4, supportedMin: 1)
        XCTAssertEqual(repeated, .failed(.protocolMismatch), "a repeated 409 at the already-lowered offer still terminates")
    }

    // MARK: - Concurrent Path A + Path B against a v4 Satellite

    func testConcurrentPathAHeldOnV5409RetriesAtV4AfterPathBLowersOffer() async throws {
        let current = ProtocolConstants.protocolVersion
        satellite.protocolRange = 1 ... 4
        satellite.holdNextPair = true

        manager.pairWithPin(server, pin: satellite.operatorPin)
        let held = await waitUntil { self.satellite.heldPairCount == 1 }
        XCTAssertTrue(held, "Path A's v\(current) offer must be parked mid-flight")
        XCTAssertEqual(manager.get(server.id)?.offeredProtocolVersion, current)

        manager.pairWithClientPin(server, clientPin: "8642")
        let staged = await waitUntil { self.satellite.lastClientPin == "8642" }
        XCTAssertTrue(staged, "Path B must lower to v4 and file the client PIN")
        XCTAssertEqual(manager.get(server.id)?.offeredProtocolVersion, 4)
        XCTAssertEqual(satellite.rejectedOffers, [current, current])
        XCTAssertTrue(failures.isEmpty)

        satellite.releaseHeldPair()

        let live = await waitUntil { self.manager.get(self.server.id)?.state == .live }
        XCTAssertTrue(live, "Path A must retry at v4 and open the session without versionMismatch: \(failures)")
        let conn = try XCTUnwrap(manager.get(server.id))
        XCTAssertEqual(conn.settledProtocolVersion, 4)
        XCTAssertEqual(conn.offeredProtocolVersion, 4)
        XCTAssertEqual(conn.protocolCompat, .satelliteUpdateAvailable)
        XCTAssertEqual(store.sharedKey(for: server.id), satellite.pairingKeyHex)
        XCTAssertNil(manager.pairingAttempts.state[server.id])
        XCTAssertTrue(failures.isEmpty)
    }

    func testConcurrentPathBHeldOnV5409RetriesAtV4AfterPathALowersOffer() async throws {
        let current = ProtocolConstants.protocolVersion
        satellite.protocolRange = 1 ... 4
        satellite.holdNextPair = true

        manager.pairWithClientPin(server, clientPin: "4286")
        let held = await waitUntil { self.satellite.heldPairCount == 1 }
        XCTAssertTrue(held, "Path B's v\(current) offer must be parked mid-flight")
        XCTAssertEqual(manager.get(server.id)?.offeredProtocolVersion, current)

        manager.pairWithPin(server, pin: "0000")
        let rejected = await waitUntil { self.manager.pairingAttempts.state[self.server.id]?.rejection == .wrongPin }
        XCTAssertTrue(rejected, "Path A must lower to v4 and receive its wrong-PIN rejection")
        XCTAssertEqual(manager.get(server.id)?.offeredProtocolVersion, 4)
        XCTAssertEqual(satellite.rejectedOffers, [current, current])

        satellite.releaseHeldPair()

        let staged = await waitUntil { self.satellite.lastClientPin == "4286" }
        XCTAssertTrue(staged, "Path B must retry at v4 and stage its client PIN instead of failing versionMismatch: \(failures)")
        XCTAssertEqual(manager.pairingAttempts.state[server.id]?.phase, .awaiting)
        XCTAssertFalse(failures.contains(.protocolMismatch))

        satellite.approveClientPin()
        let live = await waitUntil { self.manager.get(self.server.id)?.state == .live }
        XCTAssertTrue(live, "Path B approval must open the v4 session: \(failures)")
        let conn = try XCTUnwrap(manager.get(server.id))
        XCTAssertEqual(conn.settledProtocolVersion, 4)
        XCTAssertEqual(conn.protocolCompat, .satelliteUpdateAvailable)
        XCTAssertEqual(store.sharedKey(for: server.id), satellite.pairingKeyHex)
        XCTAssertFalse(failures.contains(.protocolMismatch))
    }
}
