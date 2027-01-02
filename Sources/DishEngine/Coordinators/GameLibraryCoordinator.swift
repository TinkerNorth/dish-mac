// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore

/// Layer-3 non-`@Observable` coordinator owning D-104 game library catalog loading,
/// ETag caching, offline disk hydration, Moonlight library mapping, and LAN artwork fetch.
@MainActor
package final class GameLibraryCoordinator {

    private let screen: ScreenCoordinator
    private let moonlight: MoonlightConnectionManager
    private let metadataStore: LibraryMetadataStore
    private let libraryStore: LibraryStore

    private var libraryEtags: [String: String] = [:]

    init(
        screen: ScreenCoordinator,
        moonlight: MoonlightConnectionManager,
        metadataStore: LibraryMetadataStore,
        libraryStore: LibraryStore
    ) {
        self.screen = screen
        self.moonlight = moonlight
        self.metadataStore = metadataStore
        self.libraryStore = libraryStore
    }

    func hydrateOfflineLibraries() {
        let store = metadataStore
        Task { @MainActor [weak self] in
            let loaded = await store.loadAll()
            guard let self else { return }
            for (connectionId, apps) in loaded where libraryStore.appsByConnection[connectionId] == nil && !apps.isEmpty {
                libraryStore.appsByConnection[connectionId] = apps
            }
        }
    }

    package func loadAppLibrary(connectionId: String, forceRefresh: Bool = false) {
        if ConnectionHub.isMoonlight(connectionId) {
            loadMoonlightAppLibrary(connectionId: connectionId)
            return
        }
        libraryStore.scanningConnectionIds.insert(connectionId)
        let cachedEtag = forceRefresh ? nil : libraryEtags[connectionId]
        Task { @MainActor [weak self] in
            await self?.fetchSatelliteAppLibrary(connectionId: connectionId, cachedEtag: cachedEtag)
        }
    }

    package func fetchAppArt(
        connectionId: String,
        appId: String,
        variant: ScreenAppArtVariant = .cover,
        ifNoneMatch: String? = nil
    ) async -> AppArtFetchResult {
        if ConnectionHub.isMoonlight(connectionId) {
            guard variant == .cover || variant == .hero, let host = moonlight.hostFor(connectionId) else {
                return .unavailable
            }
            return await moonlight.fetchAppAsset(host, appId: appId)
        }
        return await screen.restGateway.fetchScreenAppArt(
            for: connectionId,
            appId: appId,
            variant: variant,
            ifNoneMatch: ifNoneMatch
        )
    }

    func clearHost(_ connectionId: String) {
        libraryStore.appsByConnection.removeValue(forKey: connectionId)
        libraryEtags.removeValue(forKey: connectionId)
        let store = metadataStore
        Task { await store.remove(connectionId: connectionId) }
    }

    func migrateHost(from oldId: String, to newId: String) {
        guard oldId != newId else { return }
        if let apps = libraryStore.appsByConnection.removeValue(forKey: oldId),
           libraryStore.appsByConnection[newId] == nil
        {
            libraryStore.appsByConnection[newId] = apps
        }
        if let etag = libraryEtags.removeValue(forKey: oldId), libraryEtags[newId] == nil {
            libraryEtags[newId] = etag
        }
        let store = metadataStore
        Task { await store.migrate(from: oldId, to: newId) }
    }

    private func fetchSatelliteAppLibrary(connectionId: String, cachedEtag: String?) async {
        defer { libraryStore.scanningConnectionIds.remove(connectionId) }
        if libraryStore.appsByConnection[connectionId] == nil,
           let offline = await metadataStore.apps(for: connectionId),
           !offline.isEmpty
        {
            libraryStore.appsByConnection[connectionId] = offline
        }
        if let result = await screen.restGateway.fetchScreenLibrary(for: connectionId, ifNoneMatch: cachedEtag) {
            await applySatelliteLibraryResult(result, connectionId: connectionId)
        } else if libraryStore.appsByConnection[connectionId] == nil,
                  let stateApps = screen.snapshots[connectionId]?.state?.apps
        {
            libraryStore.appsByConnection[connectionId] = stateApps
            await metadataStore.save(stateApps, for: connectionId)
        }
    }

    private func applySatelliteLibraryResult(_ result: ScreenLibraryFetchResult, connectionId: String) async {
        if let etag = result.etag, !etag.isEmpty {
            libraryEtags[connectionId] = etag
        }
        if !result.notModified, let library = result.response {
            libraryStore.appsByConnection[connectionId] = library.apps
            await metadataStore.save(library.apps, for: connectionId)
        }
    }

    private func loadMoonlightAppLibrary(connectionId: String) {
        let vendorSource = moonlight.hostFacts[connectionId]?.vendor.displayName
        let runningGameId = moonlight.hostFacts[connectionId].flatMap { $0.currentGame != 0 ? String($0.currentGame) : nil }
        let hostApps = moonlight.hostApps[connectionId] ?? []
        let store = metadataStore
        if !hostApps.isEmpty {
            let apps = hostApps.map { app in
                let isDesktop = app.title.lowercased().contains("desktop")
                return ScreenApp(
                    id: app.id,
                    kind: isDesktop ? .desktop : .game,
                    name: app.title,
                    running: !isDesktop && runningGameId == app.id,
                    source: vendorSource,
                    hasArt: true,
                    hdrSupported: app.hdrSupported
                )
            }
            libraryStore.appsByConnection[connectionId] = apps
            Task { await store.save(apps, for: connectionId) }
        } else if libraryStore.appsByConnection[connectionId] == nil {
            Task { @MainActor [weak self] in
                if let cached = await store.apps(for: connectionId), !cached.isEmpty,
                   self?.libraryStore.appsByConnection[connectionId] == nil
                {
                    self?.libraryStore.appsByConnection[connectionId] = cached
                }
            }
        }
    }
}
