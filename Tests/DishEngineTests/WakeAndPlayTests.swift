// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.
//
// MAC-P0-2 regression tests: Wake-and-Play never recurses infinitely, deduplicates
// concurrent wake requests, and clears Moonlight user-disconnected state cleanly.

import DishCore
import DishTestSupport
import Foundation
import XCTest
@testable import DishEngine

@MainActor
final class WakeAndPlayTests: XCTestCase {

    func testWakePcDeduplicatesConcurrentRequestsAndNeverRecurses() {
        let defaults = makeDefaults()

        let store = ConnectionStore(defaults: defaults, keyStore: InMemoryKeyStore())
        let server = DiscoveredServer(
            name: "Den",
            ip: "192.0.2.50",
            udpPort: 9876,
            pairPort: 9443,
            httpPort: 9443,
            machineId: "den-wol"
        )
        let id = WifiConnection.idFor(server)
        store.remember(server)
        store.setSharedKey(FakeSatelliteRandom.hex(32), for: id)
        store.setMacAddress("AA:BB:CC:DD:EE:FF", for: id)

        let model = AppContainer(store: store, defaults: defaults)
        model.wakePc(connectionId: id, thenPlayAppId: "desktop")
        XCTAssertTrue(model.wakingConnectionIds.contains(id))
        XCTAssertNotNil(model.wakeTasks[id])

        // Second wake call updates the pending app ID without spawning a duplicate task.
        model.wakePc(connectionId: id, thenPlayAppId: "steam-bp")
        XCTAssertEqual(model.pendingWakeAppByConnection[id], "steam-bp")
        XCTAssertEqual(model.wakeTasks.count, 1)

        // Direct launchPlayAppNow never re-enters wakePc.
        model.launchPlayAppNow(connectionId: id, appId: "steam-bp")
        XCTAssertEqual(model.wakeTasks.count, 1)

        model.wakeTasks[id]?.cancel()
    }

    func testOnlyAPairedPcIsWokenToPlayOnIt() {
        let defaults = makeDefaults()
        let store = ConnectionStore(defaults: defaults, keyStore: InMemoryKeyStore())
        let server = DiscoveredServer(name: "Den", ip: "192.0.2.50", machineId: "den-wol")
        store.remember(server)
        store.setMacAddress("AA:BB:CC:DD:EE:FF", for: server.id)
        let model = AppContainer(store: store, defaults: defaults)

        model.wifi.notePairingGap(.noKey(answered: false), for: server.id)
        model.playApp(connectionId: server.id, appId: "desktop")
        XCTAssertEqual(model.wakingConnectionIds, [], "without a key the game would start on nothing")
        XCTAssertEqual(model.connections.pairing.openPairing?.server.id, server.id, "MAC-28: no-key play offers Pair")
        model.coordinators.discovery.cancelPairing(server.id)
        model.wifi.clearPairingGap(server.id)
        model.playApp(connectionId: server.id, appId: "desktop")
        XCTAssertEqual(model.wakingConnectionIds, [server.id])
        model.wakeTasks[server.id]?.cancel()
    }

    func testMoonlightClearUserDisconnectedAllowsZeroPadWakeReconnect() {
        let defaults = makeDefaults()

        let hostStore = MoonlightHostStore(defaults: defaults)
        let host = MoonlightHost(name: "Apollo", address: "192.0.2.60", uniqueId: "apollo-wol", vendor: .apollo)
        hostStore.put(RememberedMoonlightHost(host: host, paired: true))
        let manager = MoonlightConnectionManager(
            store: hostStore,
            gateway: ScriptedMoonlightGateway(),
            identity: nil,
            edges: FakeMoonlightEdges()
        )

        manager.disconnect(hostId: host.id)
        XCTAssertTrue(manager.userDisconnectedHostIds.contains(host.id))

        manager.clearUserDisconnected(host.id)
        XCTAssertFalse(manager.userDisconnectedHostIds.contains(host.id))
    }
}
