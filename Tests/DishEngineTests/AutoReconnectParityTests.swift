// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.
//
// Auto-reconnect parity rules (dish-design/docs/patterns/live-sessions.md):
// explicit user Disconnect suppresses automatic reconnects (foreground, wake,
// network recovery) until the user asks to connect again or Dish restarts,
// while system sleep does NOT suppress wake reconnect. A PC that turned this
// Mac away is not tried again by itself, not after a restart either.

import Combine
import DishCore
import DishKernelProbes
import DishTestSupport
import XCTest
@testable import DishEngine

@MainActor
final class AutoReconnectParityTests: XCTestCase {

    private var defaults: UserDefaults!
    private var store: ConnectionStore!
    private var manager: WifiConnectionManager!

    private static let server = DiscoveredServer(
        name: "LivingRoom",
        ip: "192.0.2.88",
        udpPort: 9876,
        machineId: "parity-sat"
    )

    private var id: String {
        Self.server.id
    }

    override func setUp() async throws {
        try await super.setUp()
        defaults = makeDefaults()
        store = ConnectionStore(defaults: defaults, keyStore: InMemoryKeyStore())
        manager = WifiConnectionManager(store: store)
        manager.pairing = PairingClient(transport: StubHTTPTransport.nobody)
    }

    override func tearDown() async throws {
        manager.clearRetry(id)
        try await super.tearDown()
    }

    func testUserDisconnectPreventsAutoReconnectUntilAskedOrRestarted() {
        store.remember(Self.server)
        manager.connect(to: Self.server, intent: .userInitiated)
        manager.disconnect(id: id)
        XCTAssertTrue(manager.userDisconnectedIds.contains(id))

        manager.autoReconnectAll()
        XCTAssertEqual(manager.connections[id]?.state, .idle, "autoReconnectAll must leave a user-disconnected PC alone")

        manager.resumeAfterWake()
        XCTAssertEqual(manager.connections[id]?.state, .idle, "wake must leave a user-disconnected PC alone")

        manager.connect(to: Self.server, intent: .userInitiated)
        XCTAssertFalse(manager.userDisconnectedIds.contains(id))
        XCTAssertEqual(manager.connections[id]?.state, .linking)

        // Fresh manager over the same store (Dish restart) does not carry the in-memory marker.
        manager.disconnect(id: id)
        let restarted = WifiConnectionManager(store: store)
        restarted.autoReconnectAll()
        XCTAssertNotNil(restarted.connections[id], "restarting Dish reconnects previously disconnected paired PCs")
        restarted.clearRetry(id)
    }

    func testAPcThatRefusedIsLeftAloneUntilTheUserPairsIt() async {
        store.remember(Self.server)
        manager.handleTerminalAuth(id, loud: false)
        let restarted = WifiConnectionManager(store: store)
        let pc = StubHTTPTransport { StubHTTPTransport.json(200, "{}", for: $0) }
        restarted.http = HTTPClient(transport: pc)
        restarted.pairing = PairingClient(transport: StubHTTPTransport.nobody)
        let hub = ConnectionHub(wifi: restarted, store: store, ticker: ManualTicker())
        var links: [LinkState] = []
        let watch = hub.connectionsPublisher.sink { links += $0.map(\.live) }

        restarted.autoReconnectAll()
        restarted.resumeAfterWake()
        let asked = await waitUntil(timeout: 0.2) { !pc.recorded.isEmpty }
        XCTAssertFalse(asked, "nothing is sent to it")
        XCTAssertEqual(links, [.stale], "and its row does not blink")

        restarted.connect(to: Self.server, intent: .userInitiated)
        XCTAssertEqual(links, [.stale, .connecting])
        watch.cancel()
    }

    func testSleepCloseDoesNotMarkPcUserDisconnected() {
        store.remember(Self.server)
        manager.connect(to: Self.server, intent: .userInitiated)
        manager.closeSessionsForSleep()
        XCTAssertFalse(manager.userDisconnectedIds.contains(id), "sleep is not a user disconnect")

        manager.resumeAfterWake()
        XCTAssertEqual(manager.connections[id]?.state, .linking, "wake must reopen a PC closed for sleep")
    }

    func testDidBecomeActiveReconnectsPairedPcsButSkipsUserDisconnectedOnes() {
        let activeSubject = PassthroughSubject<Void, Never>()
        let other = DiscoveredServer(name: "Office", ip: "192.0.2.89", udpPort: 9876, machineId: "parity-sat-2")
        store.remember(Self.server)
        store.remember(other)

        let model = AppContainer(
            store: store,
            lifecycle: LifecycleSignals(
                willSleep: Empty().eraseToAnyPublisher(),
                didWake: Empty().eraseToAnyPublisher(),
                didBecomeActive: activeSubject.eraseToAnyPublisher()
            ),
            defaults: defaults,
            moonlight: MoonlightConnectionManager(
                store: MoonlightHostStore(defaults: defaults),
                gateway: ScriptedMoonlightGateway(),
                identity: nil,
                edges: FakeMoonlightEdges()
            ),
            discovery: WifiConnectionManager.DiscoveryPaths {
                WifiConnectionManager.ScanResult(broadcast: [], mdns: [])
            }
        )
        model.markLocalNetworkPrimed()
        model.wifi.disconnect(id: Self.server.id)

        activeSubject.send(())

        XCTAssertNotEqual(model.wifi.connections[Self.server.id]?.state, .linking, "user-disconnected PC stays resting")
        XCTAssertEqual(model.wifi.connections[other.id]?.state, .linking, "paired PC reconnects when Dish comes forward")
        model.wifi.clearRetry(Self.server.id)
        model.wifi.clearRetry(other.id)
    }
}
