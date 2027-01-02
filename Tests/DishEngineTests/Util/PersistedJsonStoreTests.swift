// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishTestSupport
import Foundation
import XCTest
@testable import DishEngine

/// X-15: an unreadable or corrupt JSON file/preference blob must NEVER silently
/// reset to empty and overwrite stored PCs, bindings, or settings on the next write.
final class PersistedJsonStoreTests: XCTestCase {

    func testLibraryMetadataStorePreservesCorruptAndUnreadableFileInsteadOfOverwriting() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("dish-x15-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        // 1. Corrupt JSON file on disk must never be overwritten by a subsequent save().
        let corruptURL = dir.appendingPathComponent("corrupt.json")
        let corruptBytes = Data("{not valid json!!!".utf8)
        try corruptBytes.write(to: corruptURL)

        let corruptStore = LibraryMetadataStore(fileURL: corruptURL)
        let loaded = await corruptStore.loadAll()
        XCTAssertTrue(loaded.isEmpty)
        let isUnreadable = await corruptStore.backingUnreadable
        XCTAssertTrue(isUnreadable)

        await corruptStore.save([ScreenApp(id: "desktop", kind: .desktop, name: "Desktop")], for: "mid:new")
        XCTAssertEqual(
            try Data(contentsOf: corruptURL),
            corruptBytes,
            "X-15: corrupt library file must remain untouched on disk after a save"
        )

        // 2. Unreadable path (directory at fileURL -> EISDIR / read error, not ENOENT) must also be marked unreadable.
        let dirAsFile = dir.appendingPathComponent("unreadable-dir", isDirectory: true)
        try FileManager.default.createDirectory(at: dirAsFile, withIntermediateDirectories: true)
        let dirStore = LibraryMetadataStore(fileURL: dirAsFile)
        _ = await dirStore.loadAll()
        let dirUnreadable = await dirStore.backingUnreadable
        XCTAssertTrue(dirUnreadable)
    }

    @MainActor
    func testConnectionMoonlightBindingAndGlobalStoresNeverOverwriteCorruptBlobs() {
        let defaults = makeDefaults()
        let corrupt = Data("{corrupt".utf8)

        // ConnectionStore (wifi_list + screen grants + overrides)
        defaults.set(corrupt, forKey: "wifi_list")
        defaults.set(corrupt, forKey: ConnectionStore.screenGrantsKey)
        defaults.set(corrupt, forKey: "dish_pc_stream_overrides_v2")
        defaults.set(true, forKey: "dish_pc_stream_overrides_v2_migrated")
        defaults.set(corrupt, forKey: "dish_app_quick_settings_v1")

        let store = ConnectionStore(defaults: defaults, keyStore: InMemoryKeyStore())
        XCTAssertEqual(store.remembered(), [])
        store.remember(DiscoveredServer(name: "New", ip: "192.0.2.1", machineId: "new"))
        XCTAssertEqual(defaults.data(forKey: "wifi_list"), corrupt, "must not overwrite corrupt wifi_list")

        store.markScreenGranted(for: "mid:new")
        XCTAssertEqual(defaults.data(forKey: ConnectionStore.screenGrantsKey), corrupt)

        store.setPcStreamOverride(StreamSettingsOverride(resolution: .r1080p), for: "mid:new")
        XCTAssertEqual(defaults.data(forKey: "dish_pc_stream_overrides_v2"), corrupt)

        store.setAppStreamOverride(StreamSettingsOverride(refresh: .hz120), for: "mid:new", appId: "1")
        XCTAssertEqual(defaults.data(forKey: "dish_app_quick_settings_v1"), corrupt)

        // BindingMemoryStore (wifi_binding_list)
        defaults.set(corrupt, forKey: BindingMemoryStore.bindingsKey)
        let bindings = BindingMemoryStore(defaults: defaults)
        XCTAssertEqual(bindings.bindings(), [])
        bindings.remember(RememberedSatelliteBinding(slotId: "pad-1", satelliteId: "mid:new", emulatedType: nil))
        XCTAssertEqual(defaults.data(forKey: BindingMemoryStore.bindingsKey), corrupt)

        // MoonlightHostStore (hosts + bindings)
        defaults.set(corrupt, forKey: MoonlightHostStore.hostsKey)
        defaults.set(corrupt, forKey: MoonlightHostStore.bindingsKey)
        let moonStore = MoonlightHostStore(defaults: defaults)
        XCTAssertEqual(moonStore.hosts(), [])
        moonStore.put(RememberedMoonlightHost(host: MoonlightHost(name: "A", address: "192.0.2.2"), paired: true))
        XCTAssertEqual(defaults.data(forKey: MoonlightHostStore.hostsKey), corrupt)

        XCTAssertEqual(moonStore.bindings(), [])
        moonStore.putBinding(RememberedMoonlightBinding(slotId: "pad-1", hostId: "moonlight:192.0.2.2", controllerType: 0))
        XCTAssertEqual(defaults.data(forKey: MoonlightHostStore.bindingsKey), corrupt)

        // GlobalStreamSettingsStore
        defaults.set(corrupt, forKey: GlobalStreamSettingsStore.storageKey)
        let global = GlobalStreamSettingsStore(defaults: defaults)
        global.setSettings(StreamQuickSettings(resolution: .r1440p))
        XCTAssertEqual(defaults.data(forKey: GlobalStreamSettingsStore.storageKey), corrupt)
    }

    @MainActor
    func testCorruptLegacyPcOverridesArePreservedAndMigrationFlagStaysFalse() {
        let defaults = makeDefaults()
        let corruptLegacy = Data("{not valid legacy json".utf8)
        defaults.set(corruptLegacy, forKey: PcPreferencesStore.DefaultsName.pcQuickSettingsLegacy)
        XCTAssertFalse(defaults.bool(forKey: PcPreferencesStore.DefaultsName.pcStreamOverridesMigrated))

        let store = ConnectionStore(defaults: defaults, keyStore: InMemoryKeyStore())
        XCTAssertTrue(store.pcStreamOverride(for: "mid:existing").isEmpty)

        // Writing an override for another PC must NOT delete the corrupt legacy blob or mark migration complete.
        store.setPcStreamOverride(StreamSettingsOverride(resolution: .r1440p), for: "mid:other")
        XCTAssertEqual(
            defaults.data(forKey: PcPreferencesStore.DefaultsName.pcQuickSettingsLegacy),
            corruptLegacy,
            "X-15: corrupt legacy pc quick settings blob must never be deleted on a subsequent write"
        )
        XCTAssertFalse(
            defaults.bool(forKey: PcPreferencesStore.DefaultsName.pcStreamOverridesMigrated),
            "X-15: migration sentinel must remain false while legacy overrides are unreadable"
        )
        XCTAssertNil(defaults.object(forKey: PcPreferencesStore.DefaultsName.pcStreamOverridesV2))
    }

    @MainActor
    func testSlotPreferenceStorePreservesCorruptKeyWhenTogglingOtherSwitches() {
        let defaults = makeDefaults()
        let corruptMotion = "{not valid json"
        let corruptModes = "{also broken"
        defaults.set(corruptMotion, forKey: SlotPreferenceStore.motionKey)
        defaults.set(corruptModes, forKey: SlotPreferenceStore.touchpadModeKey)

        let store = SlotPreferenceStore(defaults: defaults)
        XCTAssertTrue(store.state.isEmpty)

        // Toggling an unrelated switch writes the healthy keys while leaving corrupt sibling keys untouched.
        store.setMic(true, for: "pad-1")
        XCTAssertEqual(
            defaults.string(forKey: SlotPreferenceStore.motionKey),
            corruptMotion,
            "X-15: corrupt motion_preferences must stay intact when toggling mic"
        )
        XCTAssertEqual(
            defaults.string(forKey: SlotPreferenceStore.touchpadModeKey),
            corruptModes,
            "X-15: corrupt touchpad_mode_preferences must stay intact when toggling mic"
        )
        XCTAssertEqual(SlotPreferenceStore(defaults: defaults).preferences(for: "pad-1").mic, true)
    }
}
