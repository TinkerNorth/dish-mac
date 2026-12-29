// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import Observation

/// Thin `@Observable` UI store for the D-104 game library catalog, scanning
/// state, and per-game stream overrides (`4 <= 12` flat stored properties).
@MainActor
@Observable
package final class LibraryStore {

    package internal(set) var appsByConnection: [String: [ScreenApp]] = [:]
    package internal(set) var scanningConnectionIds: Set<String> = []
    package internal(set) var overridesRevision = 0

    @ObservationIgnored weak var container: AppContainer?

    package init() {}
}

package extension LibraryStore {

    func loadAppLibrary(connectionId: String, forceRefresh: Bool = false) {
        container?.coordinators.library.loadAppLibrary(connectionId: connectionId, forceRefresh: forceRefresh)
    }

    func appStreamOverrides(for connectionId: String) -> [String: StreamSettingsOverride] {
        _ = overridesRevision
        return container?.coordinators.streamSettings.appStreamOverrides(for: connectionId) ?? [:]
    }

    func setAppStreamOverride(_ override: StreamSettingsOverride, for connectionId: String, appId: String) {
        container?.coordinators.streamSettings.setAppStreamOverride(override, for: connectionId, appId: appId)
    }

    func resetAppStreamOverride(for connectionId: String, appId: String) {
        container?.coordinators.streamSettings.resetAppStreamOverride(for: connectionId, appId: appId)
    }
}
