// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import Foundation

/// D-104 game library, authenticated LAN artwork fetching, and D-103 display
/// metrics & host capability gating intents on `AppModel`.
package extension AppModel {

    /// Hydrates cached offline libraries from disk once at startup (D-104).
    internal func hydrateOfflineLibraries() {
        let store = libraryMetadataStore
        Task { @MainActor [weak self] in
            let loaded = await store.loadAll()
            guard let self else { return }
            for (connectionId, apps) in loaded where playLibraryApps[connectionId] == nil && !apps.isEmpty {
                playLibraryApps[connectionId] = apps
            }
        }
    }

    func loadAppLibrary(connectionId: String, forceRefresh: Bool = false) {
        if ConnectionHub.isMoonlight(connectionId) {
            loadMoonlightAppLibrary(connectionId: connectionId)
            return
        }
        libraryScanningConnectionIds.insert(connectionId)
        let cachedEtag = forceRefresh ? nil : libraryEtags[connectionId]
        Task { @MainActor [weak self] in
            await self?.fetchSatelliteAppLibrary(connectionId: connectionId, cachedEtag: cachedEtag)
        }
    }

    private func fetchSatelliteAppLibrary(connectionId: String, cachedEtag: String?) async {
        defer { libraryScanningConnectionIds.remove(connectionId) }
        if playLibraryApps[connectionId] == nil,
           let offline = await libraryMetadataStore.apps(for: connectionId),
           !offline.isEmpty
        {
            playLibraryApps[connectionId] = offline
        }
        if let result = await screen.restGateway.fetchScreenLibrary(for: connectionId, ifNoneMatch: cachedEtag) {
            await applySatelliteLibraryResult(result, connectionId: connectionId)
        } else if playLibraryApps[connectionId] == nil,
                  let stateApps = screen.snapshots[connectionId]?.state?.apps
        {
            playLibraryApps[connectionId] = stateApps
            await libraryMetadataStore.save(stateApps, for: connectionId)
        }
    }

    private func applySatelliteLibraryResult(_ result: ScreenLibraryFetchResult, connectionId: String) async {
        if let etag = result.etag, !etag.isEmpty {
            libraryEtags[connectionId] = etag
        }
        if !result.notModified, let library = result.response {
            playLibraryApps[connectionId] = library.apps
            await libraryMetadataStore.save(library.apps, for: connectionId)
        }
    }

    private func loadMoonlightAppLibrary(connectionId: String) {
        let vendorSource = moonlight.hostFacts[connectionId]?.vendor.displayName
        let runningGameId = moonlight.hostFacts[connectionId].flatMap { $0.currentGame != 0 ? String($0.currentGame) : nil }
        let hostApps = moonlight.hostApps[connectionId] ?? []
        let metadataStore = libraryMetadataStore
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
            playLibraryApps[connectionId] = apps
            Task { await metadataStore.save(apps, for: connectionId) }
        } else if playLibraryApps[connectionId] == nil {
            Task { @MainActor [weak self] in
                if let cached = await metadataStore.apps(for: connectionId), !cached.isEmpty,
                   self?.playLibraryApps[connectionId] == nil
                {
                    self?.playLibraryApps[connectionId] = cached
                }
            }
        }
    }

    /// Authenticated LAN artwork fetcher backing `AppArtworkCache` (Satellite `/art` + Moonlight `/appasset`).
    func fetchAppArt(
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

    /// Updates reactive Mac display metrics on launch and monitor hotplug / profile changes
    /// (D-103, `APP-EDGE-29`), debouncing 300 ms before renegotiating `Auto` stream parameters.
    func updateDisplayMetrics(_ metrics: ScreenDisplayMetrics) {
        let changed = displayMetrics != metrics
        if changed {
            displayMetrics = metrics
        }
        if screen.playWindow.isOpen, screen.playWindow.displayMetrics != metrics {
            screen.playWindow.displayMetrics = metrics
        }
        guard changed, screen.playWindow.isOpen, let activeId = screen.playWindow.connectionId else { return }
        let quick = screen.playWindow.quickSettings
        guard quick.resolution == .auto || quick.refresh == .auto || quick.hdr == .auto else { return }
        displayMetricsDebounceTask?.cancel()
        displayMetricsDebounceTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 300_000_000)
            guard !Task.isCancelled, let self, screen.playWindow.isOpen, screen.playWindow.connectionId == activeId else {
                return
            }
            await screen.applyLiveQuickSettings(connectionId: activeId, settings: screen.playWindow.quickSettings)
        }
    }

    /// Resolves capability gating for one PC (D-98 / D-103) so unsupported options are hidden or explained calmly.
    func hostCapabilityGate(for connectionId: String) -> StreamHostCapabilityGate {
        if ConnectionHub.isMoonlight(connectionId) {
            let info = moonlight.hostFacts[connectionId]
            return StreamHostCapabilityGate(
                supportsAv1: info?.supportsAv1 ?? false,
                supportsHevc: info?.supportsHevc ?? true,
                supportsPyroWave: false,
                supportsChroma444: info?.supportsChroma444 ?? false,
                supportsHdr10: info?.supportsHdr10 ?? false,
                supportsVirtualDisplay: info?.supportsVirtualDisplay ?? false,
                maxAudioChannels: 8,
                isMoonlight: true
            )
        }
        guard let pipeline = screen.snapshots[connectionId]?.access.hostPipeline else {
            return .unrestricted
        }
        let codecs = pipeline.codecs
        let hasCodecList = !codecs.isEmpty
        let hostSupportsPyroWave = pipeline.pyrowave || (hasCodecList && codecs.contains(.pyrowave))
        return StreamHostCapabilityGate(
            supportsAv1: hasCodecList ? codecs.contains(.av1) : true,
            supportsHevc: hasCodecList ? codecs.contains(.hevc) : true,
            supportsPyroWave: HostAdapterCapabilities.supportsPyroWaveDecoder && hostSupportsPyroWave,
            supportsChroma444: pipeline.chroma444,
            supportsHdr10: pipeline.hdr10Supported ?? true,
            supportsVirtualDisplay: pipeline.driverInstalled ?? (pipeline.strategyActive != .physicalMirror),
            maxAudioChannels: max(2, pipeline.maxAudioChannels),
            isMoonlight: false
        )
    }
}
