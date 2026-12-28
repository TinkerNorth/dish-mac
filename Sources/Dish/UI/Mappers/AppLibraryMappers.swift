// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishEngine
import Foundation
import SwiftUI

/// Library filter pill identity (D-104).
enum AppLibraryFilter: Hashable, Sendable {
    case all
    case installed
    case running
    case customSettings
    case source(String)
}

/// Library sort order (D-104). Default is `Running -> Recently played -> Most played -> Name (A to Z)`.
enum AppLibrarySort: String, CaseIterable, Hashable, Sendable {
    case defaultOrder
    case recentlyPlayed
    case mostPlayed
    case nameAZ
}

struct AppLibraryFilterChip: Equatable, Identifiable {
    let filter: AppLibraryFilter
    let title: String
    let isSelected: Bool
    let foreground: Color
    let fill: Color
    let stroke: Color

    var id: AppLibraryFilter {
        filter
    }
}

struct AppLibrarySortOption: Equatable, Identifiable {
    let sort: AppLibrarySort
    let title: String

    var id: AppLibrarySort {
        sort
    }
}

struct AppLibraryCornerBadge: Equatable, Identifiable {
    let id: String
    let text: String
    let foreground: Color
    let fill: Color
    let showsGreenDot: Bool
}

/// Pure visual state for one 2:3 game poster card or 16:9 pinned launcher tile (D-104).
struct AppLibraryTileState: Equatable, Identifiable {
    let id: String
    let name: String
    let monogram: String
    let symbolName: String
    let coverRequest: AppArtworkRequest?
    let isLauncher: Bool
    let isRunning: Bool
    let hasCustomSettings: Bool
    let badges: [AppLibraryCornerBadge]
    let playLabel: String
    let settingsHelp: String
    let commandSpec: LibraryAppCommandSpec
    let closeConfirm: PcDetailCloseAppConfirmation?
    let forceCloseConfirm: PcDetailCloseAppConfirmation?
    let accessibilityLabel: String
}

struct GameInspectorMetadataRow: Equatable, Identifiable {
    let id: String
    let label: String
    let value: String
}

/// Pure visual state for the non-sheet 340 px trailing Game Detail & Settings Inspector (D-103, D-104).
struct GameInspectorState: Equatable {
    let id: String
    let name: String
    let monogram: String
    let symbolName: String
    let heroRequest: AppArtworkRequest?
    let logoRequest: AppArtworkRequest?
    let subtitle: String?
    let badges: [AppLibraryCornerBadge]
    let playTitle: String
    let closeAppTitle: String
    let closeConfirm: PcDetailCloseAppConfirmation?
    let forceCloseTitle: String
    let forceCloseConfirm: PcDetailCloseAppConfirmation?
    let closeInspectorHelp: String
    let metadataRows: [GameInspectorMetadataRow]
    let streamSettings: StreamSettingsOverrideVisual
}

/// Narrow pure inputs for `AppLibraryPage` (V14).
struct AppLibraryInputs {
    let connectionId: String
    let connections: [ConnectionSummary]
    let libraryApps: [ScreenApp]
    let snapshotApps: [ScreenApp]
    let stillRunningAppId: String?
    let moonlightApps: [MoonlightApp]
    let searchQuery: String
    let selectedFilter: AppLibraryFilter
    let selectedSort: AppLibrarySort
    let inspectedAppId: String?
    let isScanning: Bool
    let globalStreamSettings: StreamQuickSettings
    let pcStreamOverride: StreamSettingsOverride
    let appStreamOverrides: [String: StreamSettingsOverride]
    let hostCapabilities: StreamHostCapabilityGate
    let displayMetrics: ScreenDisplayMetrics
    let locale: Locale
    let now: Date

    init(
        connectionId: String,
        connections: [ConnectionSummary],
        libraryApps: [ScreenApp] = [],
        snapshotApps: [ScreenApp] = [],
        stillRunningAppId: String? = nil,
        moonlightApps: [MoonlightApp] = [],
        searchQuery: String = "",
        selectedFilter: AppLibraryFilter = .all,
        selectedSort: AppLibrarySort = .defaultOrder,
        inspectedAppId: String? = nil,
        isScanning: Bool = false,
        globalStreamSettings: StreamQuickSettings = StreamQuickSettings(),
        pcStreamOverride: StreamSettingsOverride = StreamSettingsOverride(),
        appStreamOverrides: [String: StreamSettingsOverride] = [:],
        hostCapabilities: StreamHostCapabilityGate = .unrestricted,
        displayMetrics: ScreenDisplayMetrics = ScreenDisplayMetrics(),
        locale: Locale = .current,
        now: Date = Date()
    ) {
        self.connectionId = connectionId
        self.connections = connections
        self.libraryApps = libraryApps
        self.snapshotApps = snapshotApps
        self.stillRunningAppId = stillRunningAppId
        self.moonlightApps = moonlightApps
        self.searchQuery = searchQuery
        self.selectedFilter = selectedFilter
        self.selectedSort = selectedSort
        self.inspectedAppId = inspectedAppId
        self.isScanning = isScanning
        self.globalStreamSettings = globalStreamSettings
        self.pcStreamOverride = pcStreamOverride
        self.appStreamOverrides = appStreamOverrides
        self.hostCapabilities = hostCapabilities
        self.displayMetrics = displayMetrics
        self.locale = locale
        self.now = now
    }

    init(
        connectionId: String,
        connections: [ConnectionSummary],
        libraryAppsByPc: [String: [ScreenApp]],
        snapshots: [String: PcScreenSnapshot],
        moonlightAppsByPc: [String: [MoonlightApp]],
        searchQuery: String,
        selectedFilter: AppLibraryFilter,
        selectedSort: AppLibrarySort,
        inspectedAppId: String?,
        scanningConnectionIds: Set<String>,
        globalStreamSettings: StreamQuickSettings,
        pcStreamOverride: StreamSettingsOverride,
        appStreamOverrides: [String: StreamSettingsOverride],
        hostCapabilities: StreamHostCapabilityGate,
        displayMetrics: ScreenDisplayMetrics,
        locale: Locale
    ) {
        self.init(
            connectionId: connectionId,
            connections: connections,
            libraryApps: libraryAppsByPc[connectionId] ?? [],
            snapshotApps: snapshots[connectionId]?.state?.apps ?? [],
            stillRunningAppId: snapshots[connectionId]?.stillRunningAppId,
            moonlightApps: moonlightAppsByPc[connectionId] ?? [],
            searchQuery: searchQuery,
            selectedFilter: selectedFilter,
            selectedSort: selectedSort,
            inspectedAppId: inspectedAppId,
            isScanning: scanningConnectionIds.contains(connectionId),
            globalStreamSettings: globalStreamSettings,
            pcStreamOverride: pcStreamOverride,
            appStreamOverrides: appStreamOverrides,
            hostCapabilities: hostCapabilities,
            displayMetrics: displayMetrics,
            locale: locale
        )
    }
}

struct AppLibraryPageState: Equatable {
    let pcName: String
    let countSummary: String
    let searchPrompt: String
    let refreshTitle: String
    let scanningText: String?
    let isScanning: Bool
    let filterChips: [AppLibraryFilterChip]
    let hasActiveFilters: Bool
    let clearFiltersTitle: String
    let sortLabel: String
    let sortOptions: [AppLibrarySortOption]
    let selectedSort: AppLibrarySort
    let launchersTitle: String
    let launchers: [AppLibraryTileState]
    let gamesTitle: String
    let games: [AppLibraryTileState]
    let emptyTitle: String?
    let inspector: GameInspectorState?
}

func appLibraryPageState(_ inputs: AppLibraryInputs, words: L10n = .app) -> AppLibraryPageState {
    let pc = inputs.connections.first { $0.id == inputs.connectionId }
    let pcName = pc.map(connectionTitle) ?? inputs.connectionId
    let rawApps = resolvedLibraryApps(inputs: inputs, words: words)
    let visibleApps = rawApps.filter { !$0.hidden }
    let distinctSources = distinctLibrarySources(visibleApps)
    let filtered = filterLibraryApps(visibleApps, inputs: inputs)
    let launchers = filtered.filter { isLauncherKind($0.kind) }
    let sortedGames = sortLibraryGames(filtered.filter { !isLauncherKind($0.kind) }, sort: inputs.selectedSort)
    let launcherTiles = launchers.map {
        buildLibraryTile($0, inputs: inputs, pcName: pcName, multiSource: distinctSources.count > 1, words: words)
    }
    let gameTiles = sortedGames.map {
        buildLibraryTile($0, inputs: inputs, pcName: pcName, multiSource: distinctSources.count > 1, words: words)
    }
    let totalVisible = launcherTiles.count + gameTiles.count
    let inspectedApp = inputs.inspectedAppId.flatMap { targetId in visibleApps.first { $0.id == targetId } }
    let inspector = inspectedApp.map { buildGameInspector($0, inputs: inputs, multiSource: distinctSources.count > 1, words: words) }
    let hasActiveFilters = inputs.selectedFilter != .all
        || !inputs.searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    return AppLibraryPageState(
        pcName: pcName,
        countSummary: words.nApps(totalVisible),
        searchPrompt: words.searchLibraryPlaceholder,
        refreshTitle: words.refreshLibrary,
        scanningText: inputs.isScanning ? words.scanningLibraryEllipsis : nil,
        isScanning: inputs.isScanning,
        filterChips: buildFilterChips(apps: visibleApps, sources: distinctSources, inputs: inputs, words: words),
        hasActiveFilters: hasActiveFilters,
        clearFiltersTitle: words.clearFilters,
        sortLabel: words.sortLabel,
        sortOptions: buildSortOptions(words: words),
        selectedSort: inputs.selectedSort,
        launchersTitle: words.launchersSection,
        launchers: launcherTiles,
        gamesTitle: words.gamesSection,
        games: gameTiles,
        emptyTitle: totalVisible == 0 ? words.noAppsMatchSearch : nil,
        inspector: inspector
    )
}

// MARK: - App resolution, filtering & deterministic sorting

private func resolvedLibraryApps(inputs: AppLibraryInputs, words: L10n) -> [ScreenApp] {
    if !inputs.libraryApps.isEmpty {
        return inputs.libraryApps
    }
    if !inputs.snapshotApps.isEmpty {
        return inputs.snapshotApps
    }
    if !inputs.moonlightApps.isEmpty {
        let vendorSource = inputs.connections.first { $0.id == inputs.connectionId }?.vendor?.displayName
        return inputs.moonlightApps.map { app in
            let isDesktop = app.title.localizedCaseInsensitiveContains("desktop")
            return ScreenApp(
                id: app.id,
                kind: isDesktop ? .desktop : .game,
                name: app.title,
                source: vendorSource,
                hasArt: true,
                hdrSupported: app.hdrSupported
            )
        }
    }
    return [ScreenApp(id: "desktop", kind: .desktop, name: words.desktopApp)]
}

private func isLauncherKind(_ kind: ScreenAppKind) -> Bool {
    switch kind {
    case .desktop, .steamBigPicture, .playnite: true
    case .game, .unknown: false
    }
}

private func distinctLibrarySources(_ apps: [ScreenApp]) -> [String] {
    let names = Set(apps.compactMap { normalizedSource($0.source) })
    return names.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
}

func normalizedSource(_ raw: String?) -> String? {
    guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
        return nil
    }
    return trimmed
}

private func filterLibraryApps(_ apps: [ScreenApp], inputs: AppLibraryInputs) -> [ScreenApp] {
    let query = inputs.searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
    return apps.filter { app in
        if app.hidden {
            return false
        }
        if !query.isEmpty, !matchesSearch(app, query: query) {
            return false
        }
        return matchesFilter(app, filter: inputs.selectedFilter, overrides: inputs.appStreamOverrides)
    }
}

private func matchesSearch(_ app: ScreenApp, query: String) -> Bool {
    if app.name.localizedCaseInsensitiveContains(query) {
        return true
    }
    if let source = app.source, source.localizedCaseInsensitiveContains(query) {
        return true
    }
    return app.genres.contains { $0.localizedCaseInsensitiveContains(query) }
}

private func matchesFilter(
    _ app: ScreenApp,
    filter: AppLibraryFilter,
    overrides: [String: StreamSettingsOverride]
) -> Bool {
    switch filter {
    case .all: true
    case .installed: app.installed
    case .running: app.running && app.kind != .desktop
    case .customSettings: overrides[app.id].map { !$0.isEmpty } ?? false
    case let .source(wanted): normalizedSource(app.source)?.caseInsensitiveCompare(wanted) == .orderedSame
    }
}

private func sortLibraryGames(_ games: [ScreenApp], sort: AppLibrarySort) -> [ScreenApp] {
    games.sorted { lhs, rhs in
        switch sort {
        case .defaultOrder:
            if lhs.running != rhs.running {
                return lhs.running && !rhs.running
            }
            if let cmp = compareOptionalDescending(lhs.lastPlayed, rhs.lastPlayed) {
                return cmp
            }
            if let cmp = compareOptionalDescending(lhs.playtimeMinutes, rhs.playtimeMinutes) {
                return cmp
            }
            return compareNamesAscending(lhs, rhs)
        case .recentlyPlayed:
            if let cmp = compareOptionalDescending(lhs.lastPlayed, rhs.lastPlayed) {
                return cmp
            }
            return compareNamesAscending(lhs, rhs)
        case .mostPlayed:
            if let cmp = compareOptionalDescending(lhs.playtimeMinutes, rhs.playtimeMinutes) {
                return cmp
            }
            return compareNamesAscending(lhs, rhs)
        case .nameAZ:
            return compareNamesAscending(lhs, rhs)
        }
    }
}

private func compareOptionalDescending<T: Comparable>(_ lhs: T?, _ rhs: T?) -> Bool? {
    switch (lhs, rhs) {
    case let (left?, right?) where left != right: left > right
    case (.some, .none): true
    case (.none, .some): false
    default: nil
    }
}

private func compareNamesAscending(_ lhs: ScreenApp, _ rhs: ScreenApp) -> Bool {
    let leftKey = lhs.sortTitle ?? lhs.name
    let rightKey = rhs.sortTitle ?? rhs.name
    let order = leftKey.localizedStandardCompare(rightKey)
    if order != .orderedSame {
        return order == .orderedAscending
    }
    return lhs.id < rhs.id
}

// MARK: - Filter chips, sort options, tiles & badges

private func buildFilterChips(
    apps: [ScreenApp],
    sources: [String],
    inputs: AppLibraryInputs,
    words: L10n
) -> [AppLibraryFilterChip] {
    var specs: [(AppLibraryFilter, String)] = [(.all, words.filterAll)]
    if apps.contains(where: { !$0.installed }) {
        specs.append((.installed, words.filterInstalled))
    }
    if apps.contains(where: { $0.running && $0.kind != .desktop }) {
        specs.append((.running, words.running))
    }
    for source in sources {
        specs.append((.source(source), source))
    }
    if inputs.appStreamOverrides.values.contains(where: { !$0.isEmpty }) {
        specs.append((.customSettings, words.filterCustomSettings))
    }
    return specs.map { filter, title in
        let selected = inputs.selectedFilter == filter
        return AppLibraryFilterChip(
            filter: filter,
            title: title,
            isSelected: selected,
            foreground: selected ? DishTheme.onPrimaryFill : DishTheme.onSurface,
            fill: selected ? DishTheme.primaryFill : DishTheme.surfaceDim,
            stroke: selected ? DishTheme.primary : DishTheme.outline
        )
    }
}

private func buildSortOptions(words: L10n) -> [AppLibrarySortOption] {
    [
        AppLibrarySortOption(sort: .defaultOrder, title: words.defaultBadge),
        AppLibrarySortOption(sort: .recentlyPlayed, title: words.sortRecentlyPlayed),
        AppLibrarySortOption(sort: .mostPlayed, title: words.sortMostPlayed),
        AppLibrarySortOption(sort: .nameAZ, title: words.sortNameAZ)
    ]
}

private func buildLibraryTile(
    _ app: ScreenApp,
    inputs: AppLibraryInputs,
    pcName: String,
    multiSource: Bool,
    words: L10n
) -> AppLibraryTileState {
    let name = displayAppName(app, words: words)
    let isRunning = app.running && app.kind != .desktop
    let hasCustom = inputs.appStreamOverrides[app.id].map { !$0.isEmpty } ?? false
    let coverRequest: AppArtworkRequest? = app.hasArt(for: .cover)
        ? AppArtworkRequest(
            connectionId: inputs.connectionId,
            appId: app.id,
            variant: .cover,
            etag: app.etag(for: .cover),
            maxPixelSize: 440
        )
        : nil
    let closeConfirm = makeCloseConfirm(app: app, name: name, words: words)
    let forceCloseConfirm = makeForceCloseConfirm(
        app: app,
        name: name,
        stillRunningAppId: inputs.stillRunningAppId,
        words: words
    )
    return AppLibraryTileState(
        id: app.id,
        name: name,
        monogram: appMonogram(from: name),
        symbolName: playAppSymbolName(app.kind),
        coverRequest: coverRequest,
        isLauncher: isLauncherKind(app.kind),
        isRunning: isRunning,
        hasCustomSettings: hasCustom,
        badges: cornerBadges(app: app, isRunning: isRunning, hasCustom: hasCustom, multiSource: multiSource, words: words),
        playLabel: words.play,
        settingsHelp: words.openGameSettingsHelp,
        commandSpec: LibraryAppCommandSpec(
            canResetSettings: hasCustom,
            canCloseApp: isRunning && forceCloseConfirm == nil,
            canForceClose: forceCloseConfirm != nil
        ),
        closeConfirm: closeConfirm,
        forceCloseConfirm: forceCloseConfirm,
        accessibilityLabel: words.playAppOnPc(name, pcName)
    )
}
