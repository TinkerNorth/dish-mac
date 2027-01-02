// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.
//
// Per-PC preference forwarding (`PcPreferencesStore`), persisted screen grants,
// and satellite refusal memory on `ConnectionStore` (MAC-29 / X-18).

import DishCore
import Foundation

extension ConnectionStore {

    /// Every `UserDefaults` key storing per-PC state (MAC-29 / X-18).
    static let perPcDefaultsKeys: [String] = PcPreferencesStore.defaultsKeys + [
        screenGrantsKey,
        refusalsKey
    ]

    /// Removes every per-PC preference, override, desktop-mode toggle, screen
    /// grant, and refusal stored under `connectionId` (Satellite and Moonlight).
    func forgetPerPcState(for connectionId: String) {
        pcPrefs.forget(for: connectionId)
        forgetScreenGrant(for: connectionId)
        clearRefusal(of: connectionId)
    }

    /// Moves every per-PC preference, override, desktop-mode toggle, screen
    /// grant, and refusal from `oldId` to `newId` without overwriting existing
    /// settings on `newId`. Always removes the `oldId` entries.
    func migratePerPcState(from oldId: String, to newId: String) {
        guard oldId != newId else { return }
        pcPrefs.migrate(from: oldId, to: newId)
        migrateScreenGrant(from: oldId, to: newId)
        migrateRefusal(from: oldId, to: newId)
    }

    /// Moves every Moonlight per-PC preference, override, desktop-mode toggle,
    /// and screen grant from `oldId` to `newId` without touching Satellite-only
    /// refusal storage (`wifi_refusals_v1`).
    func migrateMoonlightPerPcState(from oldId: String, to newId: String) {
        guard oldId != newId else { return }
        pcPrefs.migrate(from: oldId, to: newId)
        migrateScreenGrant(from: oldId, to: newId)
    }

    func macAddress(for connectionId: String) -> String? {
        pcPrefs.macAddress(for: connectionId)
    }

    func setMacAddress(_ mac: String?, for connectionId: String) {
        pcPrefs.setMacAddress(mac, for: connectionId)
    }

    func preferredProtocol(for connectionId: String) -> HostProtocolKind? {
        pcPrefs.preferredProtocol(for: connectionId)
    }

    func setPreferredProtocol(_ proto: HostProtocolKind?, for connectionId: String) {
        pcPrefs.setPreferredProtocol(proto, for: connectionId)
    }

    func pcStreamOverride(for connectionId: String) -> StreamSettingsOverride {
        pcPrefs.pcStreamOverride(for: connectionId)
    }

    func setPcStreamOverride(_ override: StreamSettingsOverride, for connectionId: String) {
        pcPrefs.setPcStreamOverride(override, for: connectionId)
    }

    func quickSettings(for connectionId: String) -> StreamQuickSettings {
        pcStreamOverride(for: connectionId).applied(to: StreamQuickSettings())
    }

    func setQuickSettings(_ settings: StreamQuickSettings, for connectionId: String) {
        setPcStreamOverride(StreamSettingsOverride.fromLegacy(settings), for: connectionId)
    }

    func appStreamOverride(for connectionId: String, appId: String) -> StreamSettingsOverride {
        pcPrefs.appStreamOverride(for: connectionId, appId: appId)
    }

    func setAppStreamOverride(_ override: StreamSettingsOverride, for connectionId: String, appId: String) {
        pcPrefs.setAppStreamOverride(override, for: connectionId, appId: appId)
    }

    func appStreamOverrides(for connectionId: String) -> [String: StreamSettingsOverride] {
        pcPrefs.appStreamOverrides(for: connectionId)
    }

    func clipboardSyncEnabled(for connectionId: String) -> Bool {
        pcPrefs.clipboardSyncEnabled(for: connectionId)
    }

    func setClipboardSyncEnabled(_ enabled: Bool, for connectionId: String) {
        pcPrefs.setClipboardSyncEnabled(enabled, for: connectionId)
    }

    func swapCommandControl(for connectionId: String) -> Bool {
        pcPrefs.swapCommandControl(for: connectionId)
    }

    func setSwapCommandControl(_ swap: Bool, for connectionId: String) {
        pcPrefs.setSwapCommandControl(swap, for: connectionId)
    }
}

/// Persistent per-PC screen grant and last-seen app list (`UserDefaults`),
/// so Play cards stay visible with live tiles while Not connected / Connecting.
extension ConnectionStore: ScreenGrantRepository {

    static let screenGrantsKey = "wifi_screen_grants_v1"

    func allScreenGrants() -> [String: RememberedScreenGrant] {
        if let cached = screenGrantsCache {
            return cached
        }
        let decoded: [String: RememberedScreenGrant]
        switch PersistedJsonStore.loadDefaults([String: RememberedScreenGrant].self, from: defaults, key: Self.screenGrantsKey) {
        case .absent:
            screenGrantsUnreadable = false
            decoded = [:]
        case let .loaded(parsed):
            screenGrantsUnreadable = false
            decoded = parsed
        case .unreadable:
            screenGrantsUnreadable = true
            decoded = [:]
        }
        screenGrantsCache = decoded
        return decoded
    }

    func screenGrant(for id: String) -> RememberedScreenGrant? {
        allScreenGrants()[id]
    }

    func setScreenGrant(_ grant: RememberedScreenGrant, for id: String) {
        var map = allScreenGrants()
        if map[id] == grant {
            return
        }
        map[id] = grant
        persistScreenGrants(map)
    }

    func markScreenGranted(for id: String) {
        var existing = screenGrant(for: id) ?? RememberedScreenGrant()
        if !existing.granted {
            existing.granted = true
            setScreenGrant(existing, for: id)
        }
    }

    func markScreenRevoked(for id: String) {
        guard var existing = screenGrant(for: id), existing.granted else { return }
        existing.granted = false
        setScreenGrant(existing, for: id)
    }

    func rememberScreenApps(_ apps: [ScreenApp], for id: String) {
        var existing = screenGrant(for: id) ?? RememberedScreenGrant(granted: true)
        existing.granted = true
        existing.apps = apps
        setScreenGrant(existing, for: id)
    }

    func migrateScreenGrant(from oldId: String, to newId: String) {
        guard oldId != newId else { return }
        var map = allScreenGrants()
        guard let old = map.removeValue(forKey: oldId) else { return }
        if map[newId] == nil {
            map[newId] = old
        }
        persistScreenGrants(map)
    }

    func forgetScreenGrant(for id: String) {
        var map = allScreenGrants()
        guard map.removeValue(forKey: id) != nil else { return }
        persistScreenGrants(map)
    }

    private func persistScreenGrants(_ map: [String: RememberedScreenGrant]) {
        screenGrantsCache = map
        guard !screenGrantsUnreadable else { return }
        if map.isEmpty {
            defaults.removeObject(forKey: Self.screenGrantsKey)
            return
        }
        if let data = try? JSONEncoder().encode(map) {
            defaults.set(data, forKey: Self.screenGrantsKey)
        }
    }
}

/// The satellites that turned this Mac away, until they are paired again or forgotten. Their keys went with the
/// refusal, so nothing else tells them from one this Mac never had a key for.
extension ConnectionStore {

    static let refusalsKey = "wifi_refusals_v1"

    var refusals: Set<String> {
        Set(defaults.stringArray(forKey: Self.refusalsKey) ?? [])
    }

    /// What this run learnt of the pairings, under what is on record.
    func withRefusals(_ gaps: [String: PairingGap]) -> [String: PairingGap] {
        refusals.reduce(into: gaps) { $0[$1] = .refused }
    }

    /// Only of a PC on the list: a refusal can arrive after its PC was forgotten.
    func noteRefusal(of id: String) {
        guard remembered().contains(where: { $0.id == id }) else { return }
        persistRefusals(refusals.union([id]))
    }

    func clearRefusal(of id: String) {
        persistRefusals(refusals.subtracting([id]))
    }

    /// The refusal follows its PC to another id, and ends where that one holds a key.
    func migrateRefusal(from oldId: String, to newId: String) {
        let others = refusals.subtracting([oldId, newId])
        let stands = others != refusals && sharedKey(for: newId) == nil
        persistRefusals(stands ? others.union([newId]) : others)
    }

    private func persistRefusals(_ ids: Set<String>) {
        if ids != refusals {
            if ids.isEmpty {
                defaults.removeObject(forKey: Self.refusalsKey)
            } else {
                defaults.set(ids.sorted(), forKey: Self.refusalsKey)
            }
        }
    }
}
