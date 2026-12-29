// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import Observation

/// Typed Settings page mutations so `SettingsSections` dispatches cleanly with
/// minimal view fan-in (`V15`).
package enum SettingsMutation {
    case deviceName(String)
    case textSize(TextSizeMode)
    case themeMode(ThemeMode)
    case rumbleForwarded(Bool)
    case touchpadForwarded(Bool)
    case motionForwarded(Bool)
    case lightbarMode(LightbarMode)
    case runInBackground(Bool)
    case showInMenuBar(Bool)
    case launchAtLogin(Bool)
    case keepAwakeMode(KeepAwakeMode)
    case idleTimeoutMinutes(Int)
    case keepDisplayAwake(Bool)
    case crashReportsShared(Bool)
    case updateChecksEnabled(Bool)
    case controllerUpdatesEnabled(Bool)
    case globalStreamSettings(StreamQuickSettings)
    case resetGlobalStreamSettings
    case checkForUpdatesNow
    case skipAvailableUpdate
    case checkControllerUpdatesNow
}

/// Thin `@Observable` UI store for app preferences, Settings page facts, shell
/// chrome facts, animation pause, and active display metrics (`6 <= 12` flat stored props).
@MainActor
@Observable
package final class SettingsStore {

    package internal(set) var preferences = PreferenceFacts()
    package internal(set) var pageFacts = SettingsPageFacts()
    package internal(set) var chromeFacts = ShellChromeFacts()
    package internal(set) var uiAnimationsPaused = false
    package internal(set) var displayMetrics = ScreenDisplayMetrics()

    @ObservationIgnored weak var container: AppContainer?

    package init() {}
}

package extension SettingsStore {

    func apply(_ mutation: SettingsMutation) {
        container?.coordinators.lifecycle.applySettingsMutation(mutation)
    }

    func makeTextBigger() {
        apply(.textSize(.large))
    }

    func makeTextSmaller() {
        apply(.textSize(.default))
    }

    func setShowInMenuBar(_ on: Bool) {
        apply(.showInMenuBar(on))
    }

    func pageAppeared(_ page: ObservedPage) {
        container?.coordinators.lifecycle.pageAppeared(page)
    }

    func pageDisappeared(_ page: ObservedPage) {
        container?.coordinators.lifecycle.pageDisappeared(page)
    }

    func windowAppeared() {
        container?.coordinators.lifecycle.windowAppeared()
    }

    func windowDisappeared() {
        container?.coordinators.lifecycle.windowDisappeared()
    }
}
