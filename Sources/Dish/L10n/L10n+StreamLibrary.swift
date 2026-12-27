// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Foundation

/// D-103 (Global, Per-PC, Per-Game & Live Mid-Stream Settings) and
/// D-104 (Offline Rich Game Library & Artwork) strings.
extension L10n {

    // MARK: - D-103 3-tier stream settings & live mid-stream controls

    var streamingSection: String {
        streaming
    }

    var defaultBadge: String {
        textSizeDefault
    }

    var streamDefaultsTitle: String {
        catalog.text("Stream defaults")
    }

    var streamDefaultsSubtitle: String {
        catalog.text("Used for every PC unless customized per PC or per game.")
    }

    var gameSettingsTitle: String {
        catalog.text("Game settings")
    }

    var gameSettingsMenu: String {
        catalog.text("Game Settings")
    }

    var customBadge: String {
        catalog.text("Custom")
    }

    func defaultInherited(_ value: String) -> String {
        catalog.format("Default (%@)", value)
    }

    func autoDisplaySummary(_ summary: String) -> String {
        catalog.format("Auto (%@)", summary)
    }

    var resetToDefault: String {
        catalog.text("Reset to default")
    }

    var resetToDefaultMenu: String {
        catalog.text("Reset to Default")
    }

    var nativeResolution: String {
        catalog.text("Native")
    }

    var hdrOnLabel: String {
        catalog.text("On (HDR10)")
    }

    var hdrOffLabel: String {
        catalog.text("Off (SDR)")
    }

    var colorLabel: String {
        catalog.text("Color")
    }

    var chroma420: String {
        catalog.text("4:2:0")
    }

    var chroma444: String {
        catalog.text("4:4:4")
    }

    var displayStrategyLabel: String {
        catalog.text("Display strategy")
    }

    var sessionModeLabel: String {
        catalog.text("Session mode")
    }

    var switchingEllipsis: String {
        catalog.text("Switching…")
    }

    var thisSessionScope: String {
        catalog.text("This session")
    }

    var saveForThisGame: String {
        catalog.text("Save for this game")
    }

    var saveForThisPc: String {
        catalog.text("Save for this PC")
    }

    var savedForThisGameToast: String {
        catalog.text("Saved for this game")
    }

    var savedForThisPcToast: String {
        catalog.text("Saved for this PC")
    }

    var appliesOnNextLaunch: String {
        catalog.text("Applies on next launch.")
    }

    var restartStreamToApply: String {
        catalog.text("Restart stream to apply.")
    }

    var notSupportedOnThisPc: String {
        catalog.text("Not supported on this PC")
    }

    // MARK: - D-104 Rich offline game library & inspector

    var libraryTitle: String {
        catalog.text("Library")
    }

    var searchLibraryPlaceholder: String {
        catalog.text("Search library")
    }

    var scanningLibraryEllipsis: String {
        catalog.text("Scanning library…")
    }

    var refreshLibrary: String {
        catalog.text("Refresh library")
    }

    var refreshLibraryMenu: String {
        catalog.text("Refresh Library")
    }

    var filterAll: String {
        catalog.text("All")
    }

    var filterInstalled: String {
        catalog.text("Installed")
    }

    var filterCustomSettings: String {
        catalog.text("Custom settings")
    }

    var sortLabel: String {
        catalog.text("Sort")
    }

    var sortRecentlyPlayed: String {
        catalog.text("Recently played")
    }

    var sortMostPlayed: String {
        catalog.text("Most played")
    }

    var sortNameAZ: String {
        catalog.text("Name (A to Z)")
    }

    var lastPlayedLabel: String {
        catalog.text("Last played")
    }

    var playtimeLabel: String {
        catalog.text("Playtime")
    }

    var releaseYearLabel: String {
        catalog.text("Release year")
    }

    var genresLabel: String {
        catalog.text("Genres")
    }

    var sourceLabel: String {
        catalog.text("Source")
    }

    var installSizeLabel: String {
        catalog.text("Install size")
    }

    var clearFilters: String {
        catalog.text("Clear filters")
    }

    var closeInspectorHelp: String {
        catalog.text("Close game inspector")
    }

    var openGameSettingsHelp: String {
        catalog.text("Game details and settings")
    }

    func nHours(_ count: Int) -> String {
        catalog.format("%lld hours", count)
    }

    func nMinutes(_ count: Int) -> String {
        catalog.format("%lld minutes", count)
    }

    func nApps(_ count: Int) -> String {
        catalog.format("%lld apps", count)
    }
}
