// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishKernelProbes
import XCTest
@testable import DishCore
@testable import DishEngine

/// Waking a PC: one packet, the wait for it to answer, and what was asked for meanwhile, on a clock
/// and a ticker the test moves.
@MainActor
final class WakeOnLanCoordinatorTests: XCTestCase {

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

    @MainActor
    private struct WakeRig {
        let coordinator: WakeOnLanCoordinator
        let connections: ConnectionsStore
        let wifi: WifiConnectionManager
        let sender: RecordingWakeSender
        let clock: ManualClock
        let ticker: ManualTicker

        /// The PC as the hub lists it. With no address the poll probes nothing: it only reads this.
        func list(_ live: LinkState, address: String = "") {
            connections.connections = [ConnectionSummary(
                id: "pc-wol",
                name: "Living Room",
                address: address,
                live: live,
                boundSlotId: nil,
                macAddress: "AA:BB:CC:DD:EE:FF"
            )]
        }

        /// Moves the ticker `times` over, the wake task taking its turn before and after each move.
        func poll(_ times: Int, every seconds: TimeInterval) async {
            for _ in 0 ..< times {
                await Task.yield()
                ticker.advance(by: seconds)
            }
            await Task.yield()
        }
    }

    private func makeWakeRig() -> WakeRig {
        let store = ConnectionStore(defaults: defaults, keyStore: InMemoryKeyStore())
        let wifi = WifiConnectionManager(store: store)
        let moonlight = MoonlightConnectionManager(
            store: MoonlightHostStore(defaults: defaults),
            gateway: ScriptedMoonlightGateway(),
            identity: nil
        )
        let clock = ManualClock()
        let ticker = ManualTicker(clock: clock)
        let connections = ConnectionsStore()
        let sender = RecordingWakeSender()
        let coordinator = WakeOnLanCoordinator(
            store: store,
            hub: ConnectionHub(wifi: wifi, store: store, moonlight: moonlight, ticker: ticker),
            wifi: wifi,
            moonlight: moonlight,
            screen: ScreenCoordinator(wifi: wifi, restGateway: FakeScreenRestGateway(), clock: clock, ticker: ticker),
            connectionsStore: connections,
            wakeSender: sender,
            clock: clock,
            ticker: ticker
        )
        return WakeRig(
            coordinator: coordinator,
            connections: connections,
            wifi: wifi,
            sender: sender,
            clock: clock,
            ticker: ticker
        )
    }

    func testWakeOnLanSendsMagicPacketAndQueuesPendingAppWithoutRealTimers() {
        let rig = makeWakeRig()
        let coordinator = rig.coordinator
        rig.list(.saved, address: "192.168.1.44")

        coordinator.wakePc(connectionId: "pc-wol", thenPlayAppId: "desktop")
        XCTAssertEqual(rig.sender.packets.count, 1)
        XCTAssertEqual(rig.sender.packets.first?.mac, "AA:BB:CC:DD:EE:FF")
        XCTAssertEqual(rig.sender.packets.first?.ip, "192.168.1.44")
        XCTAssertTrue(rig.connections.wake.wakingIds.contains("pc-wol"))
        XCTAssertEqual(coordinator.pendingWakeAppByConnection["pc-wol"], "desktop")

        // Second Wake-and-Play press coalesces the pending app without duplicating the UDP packet.
        coordinator.wakePc(connectionId: "pc-wol", thenPlayAppId: "steam-bp")
        XCTAssertEqual(rig.sender.packets.count, 1)
        XCTAssertEqual(coordinator.pendingWakeAppByConnection["pc-wol"], "steam-bp")

        coordinator.wakeTasks["pc-wol"]?.cancel()
    }

    func testAWakePollsAndWaitsForTheLinkOnTheInjectedTicker() async {
        let rig = makeWakeRig()
        rig.list(.saved)
        var reconnected: [String] = []
        var launched: [String] = []
        rig.coordinator.onReconnect = { reconnected.append($0) }
        rig.coordinator.onLaunchPlayAppNow = { launched.append("\($0) \($1)") }

        rig.coordinator.wakePc(connectionId: "pc-wol", thenPlayAppId: "desktop")
        await rig.poll(2, every: 1)
        XCTAssertEqual(rig.connections.wake.wakingIds, ["pc-wol"], "every poll so far found it asleep")
        rig.list(.connected)
        await rig.poll(1, every: 1)
        XCTAssertEqual(rig.connections.wake.wakingIds, [])
        XCTAssertEqual(reconnected, ["pc-wol"])
        await rig.poll(49, every: 0.2)
        XCTAssertEqual(launched, [], "the app waits for the link")
        await rig.poll(2, every: 0.2)
        XCTAssertEqual(launched, ["pc-wol desktop"], "and starts after ten seconds without one")
        rig.coordinator.cancelAll()
    }

    func testAWakeNobodyAnswersFailsAfterThirtyFivePolls() async {
        let rig = makeWakeRig()
        rig.list(.saved)
        rig.coordinator.wakePc(connectionId: "pc-wol")
        await rig.poll(34, every: 1)
        XCTAssertEqual(rig.connections.wake.failedIds, [])
        await rig.poll(1, every: 1)
        XCTAssertEqual(rig.connections.wake.failedIds, ["pc-wol"])
        rig.coordinator.cancelAll()
    }

    /// A PC that is off costs each probe its whole budget, and that is part of the thirty-five seconds.
    func testWhatASilentPcsProbesCostCountsTowardsTheWait() async {
        let rig = makeWakeRig()
        let transport = StubHTTPTransport { [clock = rig.clock] _ in
            clock.advance(by: Outbound.hostBudget)
            throw URLError(.timedOut)
        }
        rig.wifi.http = HTTPClient(transport: transport)
        rig.list(.saved, address: "192.168.1.44")
        let timers = rig.ticker.activeCount
        rig.coordinator.wakePc(connectionId: "pc-wol")
        for _ in 1 ... 40 where rig.connections.wake.failedIds.isEmpty {
            await settle { rig.ticker.activeCount > timers || !rig.connections.wake.failedIds.isEmpty }
            rig.ticker.advance(by: 1)
        }
        XCTAssertEqual(rig.connections.wake.failedIds, ["pc-wol"])
        XCTAssertEqual(transport.recorded.count, 6, "five seconds and a pause each, not thirty-five rounds")
    }

    private func settle(_ predicate: () -> Bool) async {
        let deadline = Date().addingTimeInterval(5)
        while Date() < deadline, !predicate() {
            try? await Task.sleep(nanoseconds: 1_000_000)
        }
    }
}

private final class RecordingWakeSender: WakePacketSending, Sendable {
    private let box = TestLockedBox<[(mac: String, ip: String)]>([], name: "test.wake.sender")

    var packets: [(mac: String, ip: String)] {
        box.get()
    }

    @discardableResult
    func sendMagicPacket(macAddress: String, ipAddress: String) -> Bool {
        box.mutate { $0.append((macAddress, ipAddress)) }
        return true
    }
}
