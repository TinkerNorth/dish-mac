// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.
//
// Per-PC and Per-Game persisted preferences for D-98 / D-99 / D-101 / D-103:
// - Learned or user-supplied MAC address (Wake-on-LAN)
// - Preferred protocol override (`Connection Detail › Advanced`)
// - Sparse Tier-2 Per-PC stream overrides (`dish_pc_quick_settings_v1`)
// - Sparse Tier-3 Per-Game stream overrides (`dish_app_quick_settings_v1`)
// - Opt-in Desktop Mode clipboard sync & Cmd <-> Ctrl swap

import DishCore
import Foundation

extension ConnectionStore {
    private enum DefaultsName {
        static let macAddresses = "dish_pc_mac_addresses_v1"
        static let preferredProtocols = "dish_pc_preferred_protocols_v1"
        static let pcQuickSettings = "dish_pc_quick_settings_v1"
        static let appQuickSettings = "dish_app_quick_settings_v1"
        static let clipboardSync = "dish_pc_clipboard_sync_v1"
        static let swapCmdCtrl = "dish_pc_swap_cmd_ctrl_v1"
    }

    // MARK: - Wake-on-LAN MAC address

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

    // MARK: - Preferred protocol override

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

    // MARK: - Tier-2 Per-PC Sparse Stream Overrides (D-103)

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
        writeOverrideMap(map, named: DefaultsName.pcQuickSettings)
    }

    /// Backwards-compatible resolved Per-PC quick settings against default Auto globals.
    func quickSettings(for connectionId: String) -> StreamQuickSettings {
        pcStreamOverride(for: connectionId).applied(to: StreamQuickSettings())
    }

    func setQuickSettings(_ settings: StreamQuickSettings, for connectionId: String) {
        setPcStreamOverride(StreamSettingsOverride.fromLegacy(settings), for: connectionId)
    }

    // MARK: - Tier-3 Per-Game Sparse Stream Overrides (`(connectionId, appId)`, D-103)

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

    /// Returns all active Per-Game overrides belonging to `connectionId`, keyed by `appId`.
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

    // MARK: - Private map helpers

    private func readStringMap(named name: String) -> [String: String] {
        (defaults.dictionary(forKey: name) as? [String: String]) ?? [:]
    }

    private func writeStringMap(_ map: [String: String], named name: String) {
        defaults.set(map, forKey: name)
    }

    private func readBoolMap(named name: String) -> [String: Bool] {
        (defaults.dictionary(forKey: name) as? [String: Bool]) ?? [:]
    }

    private func writeBoolMap(_ map: [String: Bool], named name: String) {
        defaults.set(map, forKey: name)
    }

    /// Reads sparse overrides, seamlessly migrating pre-D-103 full `StreamQuickSettings` blobs
    /// where untouched defaults were explicitly encoded as `"auto"` / `0` / `"balanced"`.
    private func readPcOverrideMap() -> [String: StreamSettingsOverride] {
        guard let data = defaults.data(forKey: DefaultsName.pcQuickSettings) else { return [:] }
        if let rawDict = try? JSONSerialization.jsonObject(with: data) as? [String: [String: Any]] {
            var out: [String: StreamSettingsOverride] = [:]
            for (pcId, entry) in rawDict {
                guard let entryData = try? JSONSerialization.data(withJSONObject: entry) else { continue }
                let isLegacyFull = entry["resolution"] != nil
                    && entry["refresh"] != nil
                    && entry["maxBitrateKbps"] != nil
                    && entry["hdr"] != nil
                    && entry["pacingMode"] != nil
                    && entry["codec"] != nil
                    && entry["soundFormat"] != nil
                    && entry["color"] == nil
                if isLegacyFull, let legacy = try? JSONDecoder().decode(StreamQuickSettings.self, from: entryData) {
                    let migrated = StreamSettingsOverride.fromLegacy(legacy)
                    if !migrated.isEmpty {
                        out[pcId] = migrated
                    }
                } else if let sparse = try? JSONDecoder().decode(StreamSettingsOverride.self, from: entryData), !sparse.isEmpty {
                    out[pcId] = sparse
                }
            }
            return out
        }
        return (try? JSONDecoder().decode([String: StreamSettingsOverride].self, from: data)) ?? [:]
    }

    private func readAppOverrideMap() -> [String: StreamSettingsOverride] {
        guard let data = defaults.data(forKey: DefaultsName.appQuickSettings),
              let decoded = try? JSONDecoder().decode([String: StreamSettingsOverride].self, from: data) else
        {
            return [:]
        }
        return decoded
    }

    private func writeOverrideMap(_ map: [String: StreamSettingsOverride], named name: String) {
        if map.isEmpty {
            defaults.removeObject(forKey: name)
            return
        }
        if let encoded = try? JSONEncoder().encode(map) {
            defaults.set(encoded, forKey: name)
        }
    }
}
