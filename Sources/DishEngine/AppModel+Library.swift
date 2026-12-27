// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import Foundation

/// D-104 game library, authenticated LAN artwork fetching, and D-103 display
/// metrics & host capability gating intents on `AppModel`.
package extension AppModel {

    func loadAppLibrary(connectionId: String, forceRefresh: Bool = false) {
        if ConnectionHub.isMoonlight(connectionId) {
            let vendorSource = moonlight.hostFacts[connectionId]?.vendor.displayName
            let runningGameId = moonlight.hostFacts[connectionId].flatMap { $0.currentGame != 0 ? String($0.currentGame) : nil }
            let apps = (moonlight.hostApps[connectionId] ?? []).map { app in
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
            return
        }
        libraryScanningConnectionIds.insert(connectionId)
        let cachedEtag = forceRefresh ? nil : libraryEtags[connectionId]
        Task { @MainActor [weak self] in
            guard let self else { return }
            defer { libraryScanningConnectionIds.remove(connectionId) }
            if let result = await wifi.fetchScreenLibrary(for: connectionId, ifNoneMatch: cachedEtag) {
                if let etag = result.etag, !etag.isEmpty {
                    libraryEtags[connectionId] = etag
                }
                if !result.notModified, let library = result.response {
                    playLibraryApps[connectionId] = library.apps
                }
            } else if playLibraryApps[connectionId] == nil, let stateApps = screen.snapshots[connectionId]?.state?.apps {
                playLibraryApps[connectionId] = stateApps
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
        return await wifi.fetchScreenAppArt(
            for: connectionId,
            appId: appId,
            variant: variant,
            ifNoneMatch: ifNoneMatch
        )
    }

    /// Updates reactive Mac display metrics on launch and monitor hotplug / profile changes (D-103).
    func updateDisplayMetrics(_ metrics: ScreenDisplayMetrics) {
        if displayMetrics != metrics {
            displayMetrics = metrics
        }
        if screen.playWindow.isOpen, screen.playWindow.displayMetrics != metrics {
            screen.playWindow.displayMetrics = metrics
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
