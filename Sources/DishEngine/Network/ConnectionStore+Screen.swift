// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import Foundation

/// Persistent per-PC screen grant and last-seen app list (`UserDefaults`),
/// so Play cards stay visible with live tiles while Not connected / Connecting.
extension ConnectionStore: ScreenGrantRepository {

    private static let screenGrantsKey = "wifi_screen_grants_v1"

    func allScreenGrants() -> [String: RememberedScreenGrant] {
        if let cached = screenGrantsCache {
            return cached
        }
        let decoded: [String: RememberedScreenGrant] = if let data = defaults.data(forKey: Self.screenGrantsKey),
                                                          let parsed = try? JSONDecoder().decode(
                                                              [String: RememberedScreenGrant].self,
                                                              from: data
                                                          )
        {
            parsed
        } else {
            [:]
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
        if let data = try? JSONEncoder().encode(map) {
            defaults.set(data, forKey: Self.screenGrantsKey)
        }
    }
}
