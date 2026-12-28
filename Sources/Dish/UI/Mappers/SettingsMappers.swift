// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishEngine
import Foundation
import SwiftUI

/// The light-bar picker's option words.
func lightbarModeText(_ mode: LightbarMode, words: L10n = .app) -> String {
    switch mode {
    case .followGame: words.followGame
    case .off: words.off
    }
}

/// The Mac Text size picker's option words (D-25).
func textSizeModeText(_ mode: TextSizeMode, words: L10n = .app) -> String {
    switch mode {
    case .default: words.textSizeDefault
    case .large: words.textSizeLarge
    }
}

/// One shortcut row in Settings › Setup and help (D-63, D-72).
struct ShortcutReferenceRow: Equatable, Identifiable {
    let keys: String
    let label: String
    var id: String {
        keys
    }
}

/// Everything Settings draws across its canonical sections (D-72, D-103).
struct SettingsPageState: Equatable {
    let deviceName: String
    let theme: ThemeMode
    let textSize: TextSizeMode
    let streaming: StreamQuickSettingsVisual
    let motion: Bool
    let rumble: Bool
    let touchpad: Bool
    let lightbar: LightbarMode
    let runInBackground: Bool
    let showInMenuBar: Bool
    let showsHiddenMenuBarBackgroundNote: Bool
    let launchAtLogin: Bool
    let launchAtLoginNeedsApproval: Bool
    let keepAwake: KeepAwakePreferences
    let showsIdleTimeout: Bool
    let showsDisplayAwake: Bool
    let crashReportsShared: Bool
    let showsUploadImpossible: Bool
    let showsCrashReport: Bool
    let update: UpdateRowState
    let updateChecksEnabled: Bool
    let controllerDb: ControllerDbRowState
    let shortcuts: [ShortcutReferenceRow]
    let aboutLine: String
}

/// The Updates section's status line and which of its buttons act.
struct UpdateRowState: Equatable {
    let status: String
    let statusColor: Color
    let canCheck: Bool
    let releasePage: URL?
    let offersSkip: Bool
}

func settingsPageState(
    facts: SettingsPageFacts,
    locale: Locale = .current,
    timeZone: TimeZone = .current,
    words: L10n = .app
) -> SettingsPageState {
    let preferences = facts.preferences
    return SettingsPageState(
        deviceName: preferences.deviceName,
        theme: preferences.theme,
        textSize: preferences.textSize,
        streaming: streamQuickSettingsVisual(
            preferences.globalStreamSettings,
            displayMetrics: facts.displayMetrics,
            sectionTitle: words.streamDefaultsTitle,
            subtitle: words.streamDefaultsSubtitle,
            words: words
        ),
        motion: facts.forwarding.motion,
        rumble: facts.forwarding.rumble,
        touchpad: facts.forwarding.touchpad,
        lightbar: preferences.lightbar,
        runInBackground: preferences.runInBackground,
        showInMenuBar: preferences.showInMenuBar,
        showsHiddenMenuBarBackgroundNote: !preferences.showInMenuBar && preferences.runInBackground,
        launchAtLogin: preferences.loginItemStatus == .enabled || preferences.loginItemStatus == .requiresApproval,
        launchAtLoginNeedsApproval: preferences.loginItemStatus == .requiresApproval,
        keepAwake: preferences.keepAwake,
        showsIdleTimeout: preferences.keepAwake.mode == .whileControllerActive,
        showsDisplayAwake: preferences.keepAwake.mode != .off,
        crashReportsShared: preferences.crashReportsShared,
        showsUploadImpossible: !preferences.crashUploadPossible,
        showsCrashReport: facts.crashLogPresent,
        update: updateRow(facts.update, time: facts.updateClock, words: words),
        updateChecksEnabled: preferences.updateChecksEnabled,
        controllerDb: controllerDbRow(facts.controllerDb, locale: locale, timeZone: timeZone, words: words),
        shortcuts: keyboardShortcutRows(words: words),
        aboutLine: words.aboutLine(facts.update.currentVersion)
    )
}

func keyboardShortcutRows(words: L10n = .app) -> [ShortcutReferenceRow] {
    [
        ShortcutReferenceRow(keys: "⌘1 – ⌘4", label: words.shortcutSwitchSections),
        ShortcutReferenceRow(keys: "⌘,", label: words.shortcutOpenSettings),
        ShortcutReferenceRow(keys: "⌘N", label: words.addAController),
        ShortcutReferenceRow(keys: "⌘R", label: words.scanAgain),
        ShortcutReferenceRow(keys: "⌘F", label: words.shortcutSearch),
        ShortcutReferenceRow(keys: "⌘O", label: words.shortcutOpenCard),
        ShortcutReferenceRow(keys: "⌘.", label: words.shortcutCancelPairing),
        ShortcutReferenceRow(keys: "⌘+ / ⌘−", label: words.shortcutTextSize),
        ShortcutReferenceRow(keys: "⌘[", label: words.shortcutGoBack)
    ]
}

func settingsPageState(
    facts: ShellFacts,
    locale: Locale = .current,
    timeZone: TimeZone = .current,
    words: L10n = .app
) -> SettingsPageState {
    settingsPageState(
        facts: SettingsPageFacts(
            preferences: facts.preferences,
            forwarding: facts.forwarding,
            update: facts.update,
            updateClock: facts.updateClock,
            crashLogPresent: facts.crashLogPresent,
            controllerDb: facts.controllerDb,
            wake: facts.wake
        ),
        locale: locale,
        timeZone: timeZone,
        words: words
    )
}

func updateRow(_ status: UpdateStatus, time: UpdateCheckTime, words: L10n = .app) -> UpdateRowState {
    let releasePage = showsReleasePage(status) ? URL(string: status.notesUrl) : nil
    return UpdateRowState(
        status: updateStatusText(status, time: time, words: words),
        statusColor: status.required ? DishTheme.error : DishTheme.onSurface,
        canCheck: updateCheckAllowed(status.phase),
        releasePage: releasePage,
        offersSkip: releasePage != nil && !status.required
    )
}
