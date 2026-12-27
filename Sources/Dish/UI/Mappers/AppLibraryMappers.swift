// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishEngine
import Foundation

/// Pure mapper state for the D-99 / D-101 full searchable App Library page.
struct AppLibraryTileState: Equatable, Identifiable {
    let id: String
    let name: String
    let symbolName: String
    let artKey: String
    let isRunning: Bool
    let accessibilityLabel: String
}

struct AppLibrarySectionState: Equatable, Identifiable {
    let id: String
    let title: String
    let tiles: [AppLibraryTileState]
}

struct AppLibraryPageState: Equatable {
    let pcName: String
    let searchPrompt: String
    let sections: [AppLibrarySectionState]
    let emptyTitle: String?
}

func appLibraryPageState(
    connectionId: String,
    connections: [ConnectionSummary],
    libraryAppsByPc: [String: [ScreenApp]],
    snapshots: [String: PcScreenSnapshot],
    moonlightAppsByPc: [String: [MoonlightApp]],
    searchQuery: String,
    words: L10n = .app
) -> AppLibraryPageState {
    appLibraryPageState(
        connectionId: connectionId,
        connections: connections,
        libraryApps: libraryAppsByPc[connectionId] ?? [],
        snapshotApps: snapshots[connectionId]?.state?.apps ?? [],
        moonlightApps: moonlightAppsByPc[connectionId] ?? [],
        searchQuery: searchQuery,
        words: words
    )
}

func appLibraryPageState(
    connectionId: String,
    connections: [ConnectionSummary],
    libraryApps: [ScreenApp],
    snapshotApps: [ScreenApp],
    moonlightApps: [MoonlightApp],
    searchQuery: String,
    words: L10n = .app
) -> AppLibraryPageState {
    let pc = connections.first { $0.id == connectionId }
    let pcName = pc.map(connectionTitle) ?? connectionId
    let rawApps = resolvedLibraryApps(
        libraryApps: libraryApps,
        snapshotApps: snapshotApps,
        moonlightApps: moonlightApps,
        words: words
    )
    let query = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
    let filtered = query.isEmpty
        ? rawApps
        : rawApps.filter { $0.name.localizedCaseInsensitiveContains(query) }
    let sections = groupLibrarySections(connectionId: connectionId, pcName: pcName, apps: filtered, words: words)
    return AppLibraryPageState(
        pcName: pcName,
        searchPrompt: words.searchAppsPlaceholder,
        sections: sections,
        emptyTitle: sections.isEmpty ? words.noAppsMatchSearch : nil
    )
}

private func resolvedLibraryApps(
    libraryApps: [ScreenApp],
    snapshotApps: [ScreenApp],
    moonlightApps: [MoonlightApp],
    words: L10n
) -> [ScreenApp] {
    if !libraryApps.isEmpty {
        return libraryApps
    }
    if !snapshotApps.isEmpty {
        return snapshotApps
    }
    if !moonlightApps.isEmpty {
        return moonlightApps.map { app in
            let isDesktop = app.title.localizedCaseInsensitiveContains("desktop")
            return ScreenApp(id: app.id, kind: isDesktop ? .desktop : .game, name: app.title, hasArt: true)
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

private func groupLibrarySections(
    connectionId: String,
    pcName: String,
    apps: [ScreenApp],
    words: L10n
) -> [AppLibrarySectionState] {
    let toTile: (ScreenApp) -> AppLibraryTileState = { app in
        let name = app.kind == .desktop && app.name.isEmpty ? words.desktopApp : app.name
        return AppLibraryTileState(
            id: app.id,
            name: name,
            symbolName: playAppSymbolName(app.kind),
            artKey: "\(connectionId)::\(app.id)",
            isRunning: app.running && app.kind != .desktop,
            accessibilityLabel: words.playAppOnPc(name, pcName)
        )
    }
    let launchers = apps.filter { isLauncherKind($0.kind) }
    let running = apps.filter { $0.running && $0.kind != .desktop }
    let games = apps.filter { !isLauncherKind($0.kind) }
    var sections: [AppLibrarySectionState] = []
    if !running.isEmpty {
        sections.append(AppLibrarySectionState(id: "recent", title: words.recentAppsSection, tiles: running.map(toTile)))
    }
    if !launchers.isEmpty {
        sections.append(AppLibrarySectionState(id: "launchers", title: words.launchersSection, tiles: launchers.map(toTile)))
    }
    if !games.isEmpty {
        sections.append(AppLibrarySectionState(id: "games", title: words.gamesSection, tiles: games.map(toTile)))
    }
    return sections
}
