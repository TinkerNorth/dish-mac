// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.
//
// Tier-1 Global stream defaults (`Settings › Streaming`), defaulting to 100% Auto (D-103).

import DishCore
import DishKernel
import Foundation

/// Persists device-wide Tier-1 Global stream defaults under `dish_global_stream_settings_v1`.
@MainActor
package final class GlobalStreamSettingsStore: StateSource<StreamQuickSettings> {
    static let storageKey = "dish_global_stream_settings_v1"

    private let defaults: UserDefaults
    private var backingUnreadable = false

    package init(defaults: UserDefaults) {
        self.defaults = defaults
        let initial: StreamQuickSettings
        switch PersistedJsonStore.loadDefaults(StreamQuickSettings.self, from: defaults, key: Self.storageKey) {
        case .absent:
            initial = StreamQuickSettings()
        case let .loaded(decoded):
            initial = decoded
        case .unreadable:
            backingUnreadable = true
            initial = StreamQuickSettings()
        }
        super.init(initial: initial)
    }

    package func setSettings(_ next: StreamQuickSettings) {
        guard next != state else { return }
        if !backingUnreadable {
            if next.isAllAuto {
                defaults.removeObject(forKey: Self.storageKey)
            } else if let encoded = try? JSONEncoder().encode(next) {
                defaults.set(encoded, forKey: Self.storageKey)
            }
        }
        setState(next)
    }

    package func resetToDefault() {
        setSettings(StreamQuickSettings())
    }
}
