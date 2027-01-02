// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishKernelProbes
import DishTestSupport
import XCTest
@testable import DishEngine

/// MAC-28: playing on a PC this Mac holds no key for offers Pair instead of
/// entering launch and binding free controllers.
@MainActor
final class PlaySessionCoordinatorTests: XCTestCase {

    func testPlayLaunchDecisionTable() {
        let allRecords: [PairingRecord] = [.none, .unpaired, .refused, .paired]
        let allLive: [LinkState] = [.found, .stale, .saved, .ready, .connecting, .connected, .unstable]

        for record in allRecords {
            for live in allLive {
                for identityChanged in [false, true] {
                    for hasMac in [false, true] {
                        let got = PlayLaunchDecision.decide(
                            record: record,
                            live: live,
                            identityChanged: identityChanged,
                            hasMacAddress: hasMac
                        )
                        let expected: PlayLaunchDecision = if record != .paired || live.needsPairing || identityChanged {
                            .pairFirst
                        } else if live == .saved, hasMac {
                            .wakeThenPlay
                        } else {
                            .launchNow
                        }
                        XCTAssertEqual(
                            got,
                            expected,
                            "record=\(record) live=\(live) idChanged=\(identityChanged) mac=\(hasMac)"
                        )
                    }
                }
            }
        }
    }

    func testPlayingOnUnpairedOrRefusedSatelliteOffersPairWithoutBindingFreeControllers() {
        let defaults = makeDefaults()
        let store = ConnectionStore(defaults: defaults, keyStore: InMemoryKeyStore())
        let server = DiscoveredServer(name: "Den", ip: "192.0.2.50", machineId: "den-play")
        store.remember(server)
        let container = AppContainer(store: store, defaults: defaults, ticker: ManualTicker())
        defer { container.shutdown() }

        let freePad = ControllerSlot(
            id: "pad-free",
            name: "DualSense",
            family: .dualSense,
            isConnected: true
        )
        container.controllers.slots = [freePad]

        var pairedIds: [String] = []
        var boundCalls: [(String, String)] = []
        container.coordinators.playSession.onPairConnection = { pairedIds.append($0) }
        container.coordinators.playSession.onBindController = { boundCalls.append(($0, $1)) }

        // No-key remembered Satellite PC -> offers Pair, binds zero controllers.
        container.runtime.wifi.notePairingGap(.noKey(answered: true), for: server.id)
        container.coordinators.playSession.playApp(connectionId: server.id, appId: "desktop")
        container.coordinators.playSession.launchPlayAppNow(connectionId: server.id, appId: "desktop")
        container.coordinators.playSession.showScreenHere(connectionId: server.id)
        container.coordinators.playSession.showScreenOnCast(connectionId: server.id, targetId: "cast-1")

        XCTAssertEqual(pairedIds, [server.id, server.id, server.id, server.id])
        XCTAssertTrue(boundCalls.isEmpty, "must never bind free controllers on a no-key PC")
        XCTAssertTrue(container.runtime.hub.bindings.isEmpty)

        // Refused Satellite PC -> also offers Pair, binds zero controllers.
        pairedIds.removeAll()
        store.noteRefusal(of: server.id)
        container.runtime.wifi.notePairingGap(.refused, for: server.id)
        container.coordinators.playSession.playApp(connectionId: server.id, appId: "desktop")
        XCTAssertEqual(pairedIds, [server.id])
        XCTAssertTrue(boundCalls.isEmpty)
    }

    func testPlayingOnUnpairedMoonlightOffersPairWithoutBindingOrOpeningPlayWindow() {
        let defaults = makeDefaults()
        let store = ConnectionStore(defaults: defaults, keyStore: InMemoryKeyStore())
        let hostStore = MoonlightHostStore(defaults: defaults)
        let host = MoonlightHost(name: "Living Room", address: "192.0.2.77", uniqueId: "moon-77")
        hostStore.put(RememberedMoonlightHost(host: host, paired: false, refused: true))
        let moonlight = MoonlightConnectionManager(
            store: hostStore,
            gateway: ScriptedMoonlightGateway(),
            identity: nil,
            edges: FakeMoonlightEdges()
        )
        let container = AppContainer(store: store, defaults: defaults, moonlight: moonlight, ticker: ManualTicker())
        defer { container.shutdown() }

        container.controllers.slots = [
            ControllerSlot(id: "pad-1", name: "Xbox", family: .xbox, isConnected: true)
        ]
        var pairedIds: [String] = []
        var boundCalls: [(String, String)] = []
        container.coordinators.playSession.onPairConnection = { pairedIds.append($0) }
        container.coordinators.playSession.onBindController = { boundCalls.append(($0, $1)) }

        container.coordinators.playSession.playApp(connectionId: host.id, appId: "1")
        XCTAssertEqual(pairedIds, [host.id])
        XCTAssertTrue(boundCalls.isEmpty, "must never bind free controllers on an unpaired/refused Moonlight PC")
        XCTAssertFalse(container.runtime.screen.playWindow.isOpen)
    }

    func testPlayingOnDiscoveredOnlyOrAlternateIdUnpairedPcOffersPairWithoutBinding() {
        let defaults = makeDefaults()
        let store = ConnectionStore(defaults: defaults, keyStore: InMemoryKeyStore())
        let container = AppContainer(store: store, defaults: defaults, ticker: ManualTicker())
        defer { container.shutdown() }

        container.controllers.slots = [
            ControllerSlot(id: "pad-1", name: "DualSense", family: .dualSense, isConnected: true)
        ]
        var pairedIds: [String] = []
        var boundCalls: [(String, String)] = []
        container.coordinators.playSession.onPairConnection = { pairedIds.append($0) }
        container.coordinators.playSession.onBindController = { boundCalls.append(($0, $1)) }

        // 1. Discovered-only PC (only in discoveredConnections, record == .none) -> must offer Pair.
        let discovered = ConnectionSummary(
            id: "mid:nearby-only",
            name: "Nearby",
            address: "192.0.2.81",
            live: .found,
            boundSlotId: nil,
            record: .none
        )
        container.connections.discoveredConnections = [discovered]
        container.coordinators.playSession.playApp(connectionId: discovered.id, appId: "desktop")
        XCTAssertEqual(pairedIds, [discovered.id])
        XCTAssertTrue(boundCalls.isEmpty)

        // 2. Alternate ID of an unpaired dual-protocol PC -> must also offer Pair.
        pairedIds.removeAll()
        let dualUnpaired = ConnectionSummary(
            id: "mid:dual-unpaired",
            name: "Dual",
            address: "192.0.2.82",
            live: .found,
            boundSlotId: nil,
            record: .unpaired,
            alternateIds: ["moonlight:192.0.2.82"]
        )
        container.connections.connections = [dualUnpaired]
        container.coordinators.playSession.playApp(connectionId: "moonlight:192.0.2.82", appId: "1")
        XCTAssertEqual(pairedIds, ["moonlight:192.0.2.82"])
        XCTAssertTrue(boundCalls.isEmpty)
    }
}
