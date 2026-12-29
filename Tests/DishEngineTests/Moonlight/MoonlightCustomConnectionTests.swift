// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Combine
import XCTest
@testable import DishCore
@testable import DishEngine

/// Custom connection Moonlight pairing task lifecycle: verifies that cancelling
/// either the custom-connection sheet (`cancelCustomConnection()`) or the host
/// card (`cancelMoonlightPairing(_:)`) immediately cancels the tracked pairing
/// `Task`, clears pending state, and ignores late host replies.
@MainActor
final class MoonlightCustomConnectionTests: XCTestCase {

    private var defaults: UserDefaults!
    private var suite = ""
    private var store: ConnectionStore!
    private var gateway: ScriptedMoonlightGateway!
    private var moonlight: MoonlightConnectionManager!
    private var model: AppContainer!

    override func setUp() async throws {
        try await super.setUp()
        suite = "dish.test.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suite)
        store = ConnectionStore(defaults: defaults, keyStore: InMemoryKeyStore())
        gateway = ScriptedMoonlightGateway()
        moonlight = MoonlightConnectionManager(
            store: MoonlightHostStore(defaults: defaults),
            gateway: gateway,
            identity: InMemoryMoonlightIdentity(),
            edges: FakeMoonlightEdges(),
            discover: { [] }
        )
        model = AppContainer(store: store, defaults: defaults, moonlight: moonlight)
    }

    override func tearDown() async throws {
        model = nil
        moonlight = nil
        defaults.removePersistentDomain(forName: suite)
        try await super.tearDown()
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

    func testCustomConnectionCancelImmediatelyCancelsMoonlightPairingTaskAndClearsState() async throws {
        let holdPair = gateway.holdPlain("/pair")
        gateway.answerPlain("/serverinfo", .init(status: 200, body: MoonlightManagerTestCase.unpairedInfo))

        model.openCustomConnection(proto: .moonlight)
        let outcome = await model.connectCustomConnection(
            CustomConnectionRequest(proto: .moonlight, rawAddress: "custom-pin.local")
        )
        XCTAssertEqual(outcome, .openedPairing)

        let asked = await waitUntil { holdPair.asked && self.model.moonlightPin != nil }
        XCTAssertTrue(asked)
        let trackedTask = try XCTUnwrap(moonlight.customPairingTask)
        let hostId = try XCTUnwrap(moonlight.customPairingHostId)
        XCTAssertFalse(trackedTask.isCancelled)
        XCTAssertTrue(moonlight.pairingInFlight.contains(hostId))

        // Cancelling custom connection cancels the tracked pairing Task and clears pending state immediately.
        model.cancelCustomConnection()
        XCTAssertTrue(trackedTask.isCancelled)
        XCTAssertNil(moonlight.customPairingTask)
        XCTAssertNil(moonlight.customPairingHostId)
        XCTAssertNil(moonlight.pairingTasks[hostId])
        XCTAssertFalse(moonlight.pairingInFlight.contains(hostId))
        XCTAssertNil(model.moonlightPin)

        // Late /pair reply after cancel must never persist paired trust.
        holdPair.answer(.init(status: 200, body: "<root status_code=\"200\"><paired>0</paired></root>"))
        let paired = await trackedTask.value
        XCTAssertFalse(paired)
        XCTAssertEqual(moonlight.store.host(id: hostId)?.paired, false)
        XCTAssertFalse(moonlight.verifiedHostIds.contains(hostId))
        XCTAssertNil(gateway.provenPins[hostId])
    }

    func testHostCardCancelImmediatelyCancelsCustomMoonlightPairingTaskAndClearsState() async throws {
        let holdPair = gateway.holdPlain("/pair")
        gateway.answerPlain("/serverinfo", .init(status: 200, body: MoonlightManagerTestCase.unpairedInfo))

        model.openCustomConnection(proto: .moonlight)
        let outcome = await model.connectCustomConnection(
            CustomConnectionRequest(proto: .moonlight, rawAddress: "card-pin.local")
        )
        XCTAssertEqual(outcome, .openedPairing)

        let asked = await waitUntil { holdPair.asked && self.model.moonlightPin != nil }
        XCTAssertTrue(asked)
        let trackedTask = try XCTUnwrap(moonlight.customPairingTask)
        let hostId = try XCTUnwrap(moonlight.customPairingHostId)

        // Cancelling from the host card / PIN card cancels the same tracked pairing Task immediately.
        model.cancelMoonlightPairing(hostId)
        XCTAssertTrue(trackedTask.isCancelled)
        XCTAssertNil(moonlight.customPairingTask)
        XCTAssertNil(moonlight.customPairingHostId)
        XCTAssertNil(moonlight.pairingTasks[hostId])
        XCTAssertFalse(moonlight.pairingInFlight.contains(hostId))
        XCTAssertNil(model.moonlightPin)

        holdPair.answer(.init(status: 200, body: "<root status_code=\"200\"><paired>0</paired></root>"))
        let paired = await trackedTask.value
        XCTAssertFalse(paired)
        XCTAssertEqual(moonlight.store.host(id: hostId)?.paired, false)
        XCTAssertFalse(moonlight.verifiedHostIds.contains(hostId))
        XCTAssertNil(gateway.provenPins[hostId])
    }
}
