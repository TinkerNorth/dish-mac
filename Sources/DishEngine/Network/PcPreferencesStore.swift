// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.
//
// Single owner of per-PC and per-game persisted preferences (MAC-29 / X-18 / X-15):
// - Wake-on-LAN MAC address (`dish_pc_mac_addresses_v1`)
// - Preferred protocol override (`dish_pc_preferred_protocols_v1`)
// - Sparse Tier-2 Per-PC stream overrides (`dish_pc_stream_overrides_v2`)
// - Sparse Tier-3 Per-Game stream overrides (`dish_app_quick_settings_v1`)
// - Opt-in Desktop Mode clipboard sync & Cmd <-> Ctrl swap

import DishCore
import Foundation

final class PcPreferencesStore {
    enum DefaultsName {
        static let macAddresses = "dish_pc_mac_addresses_v1"
        static let preferredProtocols = "dish_pc_preferred_protocols_v1"
        static let pcQuickSettingsLegacy = "dish_pc_quick_settings_v1"
        static let pcStreamOverridesV2 = "dish_pc_stream_overrides_v2"
        static let pcStreamOverridesMigrated = "dish_pc_stream_overrides_v2_migrated"
        static let appQuickSettings = "dish_app_quick_settings_v1"
        static let clipboardSync = "dish_pc_clipboard_sync_v1"
        static let swapCmdCtrl = "dish_pc_swap_cmd_ctrl_v1"
    }

    static let defaultsKeys: [String] = [
        DefaultsName.macAddresses,
        DefaultsName.preferredProtocols,
        DefaultsName.pcStreamOverridesV2,
        DefaultsName.appQuickSettings,
        DefaultsName.clipboardSync,
        DefaultsName.swapCmdCtrl
    ]

    private let defaults: UserDefaults
    private var pcOverridesUnreadable = false
    private var appOverridesUnreadable = false

    init(defaults: UserDefaults) {
        self.defaults = defaults
    }

    // MARK: - Single owner of Forget & ID migration (MAC-29 / X-18)

    func forget(for connectionId: String) {
        setMacAddress(nil, for: connectionId)
        setPreferredProtocol(nil, for: connectionId)
        removePcStreamOverride(for: connectionId)
        removeAllAppStreamOverrides(for: connectionId)
        removeBoolMapEntry(named: DefaultsName.clipboardSync, for: connectionId)
        removeBoolMapEntry(named: DefaultsName.swapCmdCtrl, for: connectionId)
    }

    func migrate(from oldId: String, to newId: String) {
        guard oldId != newId else { return }
        migrateStringMapEntry(named: DefaultsName.macAddresses, from: oldId, to: newId)
        migrateStringMapEntry(named: DefaultsName.preferredProtocols, from: oldId, to: newId)
        migratePcStreamOverride(from: oldId, to: newId)
        migrateAppStreamOverrides(from: oldId, to: newId)
        migrateBoolMapEntry(named: DefaultsName.clipboardSync, from: oldId, to: newId)
        migrateBoolMapEntry(named: DefaultsName.swapCmdCtrl, from: oldId, to: newId)
    }

    // MARK: - Wake-on-LAN MAC address & preferred protocol

    func macAddress(for connectionId: String) -> String? {
        readStringMap(named: DefaultsName.macAddresses)[connectionId]
    }

    func setMacAddress(_ mac: String?, for connectionId: String) {
        var map = readStringMap(named: DefaultsName.macAddresses)
        if let normalized = normalizeMacAddress(mac) {
            map[connectionId] = normalized
        } else {
            map.removeValue(forKey: connectionId)
        }
        writeStringMap(map, named: DefaultsName.macAddresses)
    }

    func preferredProtocol(for connectionId: String) -> HostProtocolKind? {
        readStringMap(named: DefaultsName.preferredProtocols)[connectionId].flatMap(HostProtocolKind.init(rawValue:))
    }

    func setPreferredProtocol(_ proto: HostProtocolKind?, for connectionId: String) {
        var map = readStringMap(named: DefaultsName.preferredProtocols)
        if let proto {
            map[connectionId] = proto.rawValue
        } else {
            map.removeValue(forKey: connectionId)
        }
        writeStringMap(map, named: DefaultsName.preferredProtocols)
    }

    // MARK: - Tier-2 Per-PC & Tier-3 Per-Game Sparse Stream Overrides (D-103)

    func pcStreamOverride(for connectionId: String) -> StreamSettingsOverride {
        readPcOverrideMap()[connectionId] ?? StreamSettingsOverride()
    }

    func setPcStreamOverride(_ override: StreamSettingsOverride, for connectionId: String) {
        var map = readPcOverrideMap()
        if override.isEmpty {
            map.removeValue(forKey: connectionId)
        } else {
            map[connectionId] = override
        }
        writeOverrideMap(map, named: DefaultsName.pcStreamOverridesV2)
        defaults.set(true, forKey: DefaultsName.pcStreamOverridesMigrated)
        defaults.removeObject(forKey: DefaultsName.pcQuickSettingsLegacy)
    }

    func appStreamOverride(for connectionId: String, appId: String) -> StreamSettingsOverride {
        let key = StreamSettingsCascade.appOverrideKey(connectionId: connectionId, appId: appId)
        return readAppOverrideMap()[key] ?? StreamSettingsOverride()
    }

    func setAppStreamOverride(_ override: StreamSettingsOverride, for connectionId: String, appId: String) {
        let key = StreamSettingsCascade.appOverrideKey(connectionId: connectionId, appId: appId)
        var map = readAppOverrideMap()
        if override.isEmpty {
            map.removeValue(forKey: key)
        } else {
            map[key] = override
        }
        writeOverrideMap(map, named: DefaultsName.appQuickSettings)
    }

    func appStreamOverrides(for connectionId: String) -> [String: StreamSettingsOverride] {
        let prefix = "\(connectionId)::"
        var out: [String: StreamSettingsOverride] = [:]
        for (compositeKey, value) in readAppOverrideMap() where compositeKey.hasPrefix(prefix) && !value.isEmpty {
            let appId = String(compositeKey.dropFirst(prefix.count))
            out[appId] = value
        }
        return out
    }

    // MARK: - Desktop Mode opt-in Clipboard Sync & Cmd<->Ctrl swap (D-99)

    func clipboardSyncEnabled(for connectionId: String) -> Bool {
        readBoolMap(named: DefaultsName.clipboardSync)[connectionId] ?? false
    }

    func setClipboardSyncEnabled(_ enabled: Bool, for connectionId: String) {
        var map = readBoolMap(named: DefaultsName.clipboardSync)
        map[connectionId] = enabled
        writeBoolMap(map, named: DefaultsName.clipboardSync)
    }

    func swapCommandControl(for connectionId: String) -> Bool {
        readBoolMap(named: DefaultsName.swapCmdCtrl)[connectionId] ?? false
    }

    func setSwapCommandControl(_ swap: Bool, for connectionId: String) {
        var map = readBoolMap(named: DefaultsName.swapCmdCtrl)
        map[connectionId] = swap
        writeBoolMap(map, named: DefaultsName.swapCmdCtrl)
    }

    // MARK: - Private helpers

    private func readStringMap(named name: String) -> [String: String] {
        (defaults.dictionary(forKey: name) as? [String: String]) ?? [:]
    }

    private func writeStringMap(_ map: [String: String], named name: String) {
        if map.isEmpty {
            defaults.removeObject(forKey: name)
            return
        }
        defaults.set(map, forKey: name)
    }

    private func readBoolMap(named name: String) -> [String: Bool] {
        (defaults.dictionary(forKey: name) as? [String: Bool]) ?? [:]
    }

    private func writeBoolMap(_ map: [String: Bool], named name: String) {
        if map.isEmpty {
            defaults.removeObject(forKey: name)
            return
        }
        defaults.set(map, forKey: name)
    }

    private func removeBoolMapEntry(named name: String, for connectionId: String) {
        var map = readBoolMap(named: name)
        guard map.removeValue(forKey: connectionId) != nil else { return }
        writeBoolMap(map, named: name)
    }

    private func migrateStringMapEntry(named name: String, from oldId: String, to newId: String) {
        var map = readStringMap(named: name)
        guard let old = map.removeValue(forKey: oldId) else { return }
        if map[newId] == nil {
            map[newId] = old
        }
        writeStringMap(map, named: name)
    }

    private func migrateBoolMapEntry(named name: String, from oldId: String, to newId: String) {
        var map = readBoolMap(named: name)
        guard let old = map.removeValue(forKey: oldId) else { return }
        if map[newId] == nil {
            map[newId] = old
        }
        writeBoolMap(map, named: name)
    }

    private func removePcStreamOverride(for connectionId: String) {
        guard defaults.data(forKey: DefaultsName.pcStreamOverridesV2) != nil
            || defaults.data(forKey: DefaultsName.pcQuickSettingsLegacy) != nil else { return }
        var map = readPcOverrideMap()
        guard map.removeValue(forKey: connectionId) != nil else { return }
        writeOverrideMap(map, named: DefaultsName.pcStreamOverridesV2)
        defaults.set(true, forKey: DefaultsName.pcStreamOverridesMigrated)
        defaults.removeObject(forKey: DefaultsName.pcQuickSettingsLegacy)
    }

    private func migratePcStreamOverride(from oldId: String, to newId: String) {
        var map = readPcOverrideMap()
        guard let old = map.removeValue(forKey: oldId) else { return }
        if map[newId] == nil {
            map[newId] = old
        }
        writeOverrideMap(map, named: DefaultsName.pcStreamOverridesV2)
        defaults.set(true, forKey: DefaultsName.pcStreamOverridesMigrated)
        defaults.removeObject(forKey: DefaultsName.pcQuickSettingsLegacy)
    }

    private func removeAllAppStreamOverrides(for connectionId: String) {
        let prefix = "\(connectionId)::"
        var map = readAppOverrideMap()
        let before = map.count
        map = map.filter { !$0.key.hasPrefix(prefix) }
        guard map.count != before else { return }
        writeOverrideMap(map, named: DefaultsName.appQuickSettings)
    }

    private func migrateAppStreamOverrides(from oldId: String, to newId: String) {
        let oldPrefix = "\(oldId)::"
        var map = readAppOverrideMap()
        let matching = map.filter { $0.key.hasPrefix(oldPrefix) }
        guard !matching.isEmpty else { return }
        for (oldKey, value) in matching {
            map.removeValue(forKey: oldKey)
            let appId = String(oldKey.dropFirst(oldPrefix.count))
            let newKey = StreamSettingsCascade.appOverrideKey(connectionId: newId, appId: appId)
            if map[newKey] == nil {
                map[newKey] = value
            }
        }
        writeOverrideMap(map, named: DefaultsName.appQuickSettings)
    }

    private func readPcOverrideMap() -> [String: StreamSettingsOverride] {
        if defaults.bool(forKey: DefaultsName.pcStreamOverridesMigrated)
            || defaults.object(forKey: DefaultsName.pcStreamOverridesV2) != nil
        {
            return loadPcOverridesV2()
        }
        return loadAndMigrateLegacyPcOverrides()
    }

    private func loadPcOverridesV2() -> [String: StreamSettingsOverride] {
        switch PersistedJsonStore.loadDefaults(
            [String: StreamSettingsOverride].self,
            from: defaults,
            key: DefaultsName.pcStreamOverridesV2
        ) {
        case .absent:
            pcOverridesUnreadable = false
            return [:]
        case let .loaded(decoded):
            pcOverridesUnreadable = false
            return decoded
        case .unreadable:
            pcOverridesUnreadable = true
            return [:]
        }
    }

    private func loadAndMigrateLegacyPcOverrides() -> [String: StreamSettingsOverride] {
        switch PersistedJsonStore.loadDefaults(
            [String: LegacyPcSettingEntry].self,
            from: defaults,
            key: DefaultsName.pcQuickSettingsLegacy
        ) {
        case .absent:
            pcOverridesUnreadable = false
            return [:]
        case let .loaded(decoded):
            pcOverridesUnreadable = false
            let migrated = decoded.compactMapValues(\.override)
            writeOverrideMap(migrated, named: DefaultsName.pcStreamOverridesV2)
            defaults.set(true, forKey: DefaultsName.pcStreamOverridesMigrated)
            defaults.removeObject(forKey: DefaultsName.pcQuickSettingsLegacy)
            return migrated
        case .unreadable:
            pcOverridesUnreadable = true
            return [:]
        }
    }

    private struct LegacyPcSettingEntry: Decodable {
        let override: StreamSettingsOverride?

        init(from decoder: Decoder) throws {
            if let legacy = try? StreamQuickSettings(from: decoder) {
                let converted = StreamSettingsOverride.fromLegacy(legacy)
                override = converted.isEmpty ? nil : converted
            } else if let sparse = try? StreamSettingsOverride(from: decoder), !sparse.isEmpty {
                override = sparse
            } else {
                override = nil
            }
        }
    }

    private func readAppOverrideMap() -> [String: StreamSettingsOverride] {
        switch PersistedJsonStore.loadDefaults(
            [String: StreamSettingsOverride].self,
            from: defaults,
            key: DefaultsName.appQuickSettings
        ) {
        case .absent:
            appOverridesUnreadable = false
            return [:]
        case let .loaded(decoded):
            appOverridesUnreadable = false
            return decoded
        case .unreadable:
            appOverridesUnreadable = true
            return [:]
        }
    }

    private func writeOverrideMap(_ map: [String: StreamSettingsOverride], named name: String) {
        if name == DefaultsName.pcStreamOverridesV2, pcOverridesUnreadable {
            return
        }
        if name == DefaultsName.appQuickSettings, appOverridesUnreadable {
            return
        }
        if map.isEmpty {
            defaults.removeObject(forKey: name)
            return
        }
        if let encoded = try? JSONEncoder().encode(map) {
            defaults.set(encoded, forKey: name)
        }
    }
}
