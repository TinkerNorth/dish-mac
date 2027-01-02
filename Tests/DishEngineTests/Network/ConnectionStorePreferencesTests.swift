// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishKernelProbes
import DishTestSupport
import Foundation
import XCTest
@testable import DishEngine

/// MAC-29 & X-18: one owner (`ConnectionStore.forgetPerPcState` / `migratePerPcState`)
/// removes 100% of a PC's stored state on Forget and migrates 100% across ID changes,
/// for both Satellite and Moonlight PCs.
@MainActor
final class ConnectionStorePreferencesTests: XCTestCase {

    func testForgetSatelliteRemovesEveryPerPcPreferenceAndLeavesOtherPcsIntact() {
        let defaults = makeDefaults()
        let keyStore = InMemoryKeyStore()
        let store = ConnectionStore(defaults: defaults, keyStore: keyStore)

        let pcA = DiscoveredServer(name: "Den", ip: "192.0.2.10", machineId: "pc-a")
        let pcB = DiscoveredServer(name: "Study", ip: "192.0.2.20", machineId: "pc-b")
        store.remember(pcA)
        store.remember(pcB)

        populateAllPerPcPreferences(store: store, id: pcA.id, mac: "AA:BB:CC:DD:EE:01", proto: .moonlight)
        populateAllPerPcPreferences(store: store, id: pcB.id, mac: "AA:BB:CC:DD:EE:02", proto: .satellite)
        store.bindingMemory.remember(RememberedSatelliteBinding(slotId: "pad-1", satelliteId: pcA.id, emulatedType: nil))
        store.bindingMemory.remember(RememberedSatelliteBinding(slotId: "pad-2", satelliteId: pcB.id, emulatedType: nil))

        store.forget(pcA.id)

        // Zero leftovers for pcA across every per-PC accessor.
        XCTAssertNil(store.macAddress(for: pcA.id))
        XCTAssertNil(store.preferredProtocol(for: pcA.id))
        XCTAssertTrue(store.pcStreamOverride(for: pcA.id).isEmpty)
        XCTAssertTrue(store.appStreamOverrides(for: pcA.id).isEmpty)
        XCTAssertFalse(store.clipboardSyncEnabled(for: pcA.id))
        XCTAssertFalse(store.swapCommandControl(for: pcA.id))
        XCTAssertNil(store.screenGrant(for: pcA.id))
        XCTAssertFalse(store.refusals.contains(pcA.id))
        XCTAssertFalse(store.bindingMemory.bindings().contains { $0.satelliteId == pcA.id })

        // pcB remains untouched.
        XCTAssertEqual(store.macAddress(for: pcB.id), "AA:BB:CC:DD:EE:02")
        XCTAssertEqual(store.preferredProtocol(for: pcB.id), .satellite)
        XCTAssertEqual(store.pcStreamOverride(for: pcB.id).resolution, .r1080p)
        XCTAssertEqual(store.appStreamOverride(for: pcB.id, appId: "steam").refresh, .hz120)
        XCTAssertTrue(store.clipboardSyncEnabled(for: pcB.id))
        XCTAssertTrue(store.swapCommandControl(for: pcB.id))
        XCTAssertNotNil(store.screenGrant(for: pcB.id))
        XCTAssertTrue(store.refusals.contains(pcB.id))
        XCTAssertTrue(store.bindingMemory.bindings().contains { $0.satelliteId == pcB.id })

        // Forgetting the last PC removes every per-PC key cleanly from UserDefaults.
        store.forget(pcB.id)
        for key in ConnectionStore.perPcDefaultsKeys {
            XCTAssertNil(defaults.object(forKey: key), "key \(key) should be removed once all PCs are forgotten")
        }
    }

    func testForgetMoonlightViaCoordinatorRemovesEveryPerPcPreference() {
        let defaults = makeDefaults()
        let store = ConnectionStore(defaults: defaults, keyStore: InMemoryKeyStore())
        let hostStore = MoonlightHostStore(defaults: defaults)
        let host = MoonlightHost(name: "Apollo", address: "192.0.2.55", uniqueId: "apollo-55")
        hostStore.put(RememberedMoonlightHost(host: host, paired: true))
        let moonlight = MoonlightConnectionManager(
            store: hostStore,
            gateway: ScriptedMoonlightGateway(),
            identity: nil,
            edges: FakeMoonlightEdges()
        )
        let container = AppContainer(store: store, defaults: defaults, moonlight: moonlight, ticker: ManualTicker())
        defer { container.shutdown() }

        populateAllPerPcPreferences(store: store, id: host.id, mac: "11:22:33:44:55:66", proto: .moonlight)
        XCTAssertTrue(container.coordinators.streamSettings.swapCommandControl(for: host.id))

        container.coordinators.discovery.forget(host.id)

        XCTAssertNil(store.macAddress(for: host.id))
        XCTAssertNil(store.preferredProtocol(for: host.id))
        XCTAssertTrue(store.pcStreamOverride(for: host.id).isEmpty)
        XCTAssertTrue(store.appStreamOverrides(for: host.id).isEmpty)
        XCTAssertFalse(store.clipboardSyncEnabled(for: host.id))
        XCTAssertFalse(store.swapCommandControl(for: host.id))
        XCTAssertFalse(container.coordinators.streamSettings.swapCommandControl(for: host.id))
    }

    func testLegacyRowUpgradeAndAddressMigrationCarryEveryPerPcPreferenceForward() {
        let defaults = makeDefaults()
        let store = ConnectionStore(defaults: defaults, keyStore: InMemoryKeyStore())

        let legacy = DiscoveredServer(name: "Rig", ip: "192.0.2.30", udpPort: 9876, machineId: "")
        store.remember(legacy)
        populateAllPerPcPreferences(store: store, id: legacy.id, mac: "AA:11:BB:22:CC:33", proto: .satellite)
        store.bindingMemory.remember(RememberedSatelliteBinding(slotId: "pad-1", satelliteId: legacy.id, emulatedType: 2))

        // 1. Scan supplies a stable machineId -> collapseLegacyGhosts migrates all per-PC state + bindings.
        let stable = DiscoveredServer(name: "Rig", ip: "192.0.2.30", udpPort: 9876, machineId: "rig-stable")
        store.remember(stable)

        XCTAssertNil(store.macAddress(for: legacy.id))
        XCTAssertEqual(store.macAddress(for: stable.id), "AA:11:BB:22:CC:33")
        XCTAssertEqual(store.preferredProtocol(for: stable.id), .satellite)
        XCTAssertEqual(store.pcStreamOverride(for: stable.id).resolution, .r1080p)
        XCTAssertEqual(store.appStreamOverride(for: stable.id, appId: "steam").refresh, .hz120)
        XCTAssertTrue(store.clipboardSyncEnabled(for: stable.id))
        XCTAssertTrue(store.swapCommandControl(for: stable.id))
        XCTAssertEqual(store.screenGrant(for: stable.id)?.granted, true)
        XCTAssertTrue(store.refusals.contains(stable.id))
        XCTAssertEqual(store.bindingMemory.bindings().first?.satelliteId, stable.id)

        // 2. Legacy ID edit via replaceLegacyRow also migrates every per-PC preference cleanly.
        let legacy2 = DiscoveredServer(name: "Box", ip: "192.0.2.40", udpPort: 9876, machineId: "")
        store.remember(legacy2)
        populateAllPerPcPreferences(store: store, id: legacy2.id, mac: "DD:EE:FF:00:11:22", proto: .moonlight)
        let moved = DiscoveredServer(name: "Box", ip: "192.0.2.41", udpPort: 9876, machineId: "")
        store.replaceLegacyRow(oldId: legacy2.id, with: moved)

        XCTAssertNil(store.macAddress(for: legacy2.id))
        XCTAssertEqual(store.macAddress(for: moved.id), "DD:EE:FF:00:11:22")
        XCTAssertEqual(store.preferredProtocol(for: moved.id), .moonlight)
        XCTAssertEqual(store.pcStreamOverride(for: moved.id).resolution, .r1080p)
        XCTAssertEqual(store.appStreamOverride(for: moved.id, appId: "steam").refresh, .hz120)
        XCTAssertTrue(store.clipboardSyncEnabled(for: moved.id))
        XCTAssertTrue(store.swapCommandControl(for: moved.id))
    }

    private func populateAllPerPcPreferences(
        store: ConnectionStore,
        id: String,
        mac: String,
        proto: HostProtocolKind
    ) {
        store.setMacAddress(mac, for: id)
        store.setPreferredProtocol(proto, for: id)
        store.setPcStreamOverride(StreamSettingsOverride(resolution: .r1080p), for: id)
        store.setAppStreamOverride(StreamSettingsOverride(refresh: .hz120), for: id, appId: "steam")
        store.setClipboardSyncEnabled(true, for: id)
        store.setSwapCommandControl(true, for: id)
        store.rememberScreenApps([ScreenApp(id: "steam", kind: .steamBigPicture, name: "Steam")], for: id)
        store.noteRefusal(of: id)
    }
}
