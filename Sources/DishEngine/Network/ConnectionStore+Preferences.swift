// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.
//
// Per-PC persisted preferences for D-98 / D-99 / D-101:
// - Learned or user-supplied MAC address (Wake-on-LAN)
// - Preferred protocol override (`Connection Detail › Advanced`)
// - 6-control Stream Quick Settings (`StreamQuickSettings`)
// - Opt-in Desktop Mode clipboard sync & Cmd <-> Ctrl swap

import DishCore
import Foundation

extension ConnectionStore {
    private enum DefaultsName {
        static let macAddresses = "dish_pc_mac_addresses_v1"
        static let preferredProtocols = "dish_pc_preferred_protocols_v1"
        static let quickSettings = "dish_pc_quick_settings_v1"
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

    // MARK: - Per-PC 6-control Stream Quick Settings (D-101)

    func quickSettings(for connectionId: String) -> StreamQuickSettings {
        readQuickSettingsMap()[connectionId] ?? StreamQuickSettings()
    }

    func setQuickSettings(_ settings: StreamQuickSettings, for connectionId: String) {
        var map = readQuickSettingsMap()
        if settings.isAllAuto {
            map.removeValue(forKey: connectionId)
        } else {
            map[connectionId] = settings
        }
        if let encoded = try? JSONEncoder().encode(map) {
            defaults.set(encoded, forKey: DefaultsName.quickSettings)
        }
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

    private func readQuickSettingsMap() -> [String: StreamQuickSettings] {
        guard let data = defaults.data(forKey: DefaultsName.quickSettings),
              let decoded = try? JSONDecoder().decode([String: StreamQuickSettings].self, from: data) else
        {
            return [:]
        }
        return decoded
    }
}
