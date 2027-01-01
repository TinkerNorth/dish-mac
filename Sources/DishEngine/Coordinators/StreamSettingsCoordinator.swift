// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore

/// Layer-3 non-`@Observable` coordinator owning D-103 3-tier stream settings cascade
/// (`Global -> Per-PC -> Per-Game -> Live`), D-99 Desktop Mode preferences (`clipboardSync`,
/// `swapCommandControl`), and host capability gating via injected hardware probe protocols.
@MainActor
package final class StreamSettingsCoordinator {

    private let store: ConnectionStore
    private let screen: ScreenCoordinator
    private let moonlight: MoonlightConnectionManager
    private let globalPreferences: GlobalStreamSettingsStore
    private let hardwareCaps: any HardwareCapabilitiesProviding
    private let audioOutputInfo: any AudioOutputInfoProviding
    private let connectionsStore: ConnectionsStore
    private let libraryStore: LibraryStore
    private let onSwapCommandControlChanged: (String, Bool) -> Void

    private var cachedSwapCommandControlByPc: [String: Bool] = [:]

    init(
        store: ConnectionStore,
        screen: ScreenCoordinator,
        moonlight: MoonlightConnectionManager,
        globalPreferences: GlobalStreamSettingsStore,
        hardwareCaps: any HardwareCapabilitiesProviding,
        audioOutputInfo: any AudioOutputInfoProviding,
        connectionsStore: ConnectionsStore,
        libraryStore: LibraryStore,
        onSwapCommandControlChanged: @escaping (String, Bool) -> Void = { _, _ in }
    ) {
        self.store = store
        self.screen = screen
        self.moonlight = moonlight
        self.globalPreferences = globalPreferences
        self.hardwareCaps = hardwareCaps
        self.audioOutputInfo = audioOutputInfo
        self.connectionsStore = connectionsStore
        self.libraryStore = libraryStore
        self.onSwapCommandControlChanged = onSwapCommandControlChanged
    }

    // MARK: - D-103 3-Tier Cascade

    package func pcStreamOverride(for connectionId: String) -> StreamSettingsOverride {
        store.pcStreamOverride(for: connectionId)
    }

    package func setPcStreamOverride(_ override: StreamSettingsOverride, for connectionId: String) {
        store.setPcStreamOverride(override, for: connectionId)
        bumpOverrideRevisions()
        if screen.playWindow.connectionId == connectionId {
            let resolved = resolvedStreamSettings(for: connectionId, appId: screen.playWindow.appId)
            Task { @MainActor [weak self] in
                await self?.screen.applyLiveQuickSettings(connectionId: connectionId, settings: resolved)
            }
        }
    }

    package func resetPcStreamOverride(for connectionId: String) {
        setPcStreamOverride(StreamSettingsOverride(), for: connectionId)
    }

    package func appStreamOverride(for connectionId: String, appId: String) -> StreamSettingsOverride {
        store.appStreamOverride(for: connectionId, appId: appId)
    }

    package func appStreamOverrides(for connectionId: String) -> [String: StreamSettingsOverride] {
        store.appStreamOverrides(for: connectionId)
    }

    package func setAppStreamOverride(_ override: StreamSettingsOverride, for connectionId: String, appId: String) {
        store.setAppStreamOverride(override, for: connectionId, appId: appId)
        bumpOverrideRevisions()
        if screen.playWindow.connectionId == connectionId, screen.playWindow.appId == appId {
            let resolved = resolvedStreamSettings(for: connectionId, appId: appId)
            Task { @MainActor [weak self] in
                await self?.screen.applyLiveQuickSettings(connectionId: connectionId, settings: resolved)
            }
        }
    }

    package func resetAppStreamOverride(for connectionId: String, appId: String) {
        setAppStreamOverride(StreamSettingsOverride(), for: connectionId, appId: appId)
    }

    package func resolvedStreamSettings(for connectionId: String, appId: String? = nil) -> StreamQuickSettings {
        screen.resolvedStreamSettings(connectionId: connectionId, appId: appId)
    }

    package func applyLiveStreamSettings(_ settings: StreamQuickSettings, for connectionId: String) {
        Task { @MainActor [weak self] in
            await self?.screen.applyLiveQuickSettings(connectionId: connectionId, settings: settings)
        }
    }

    package func performLiveSettingsAction(_ action: PlayStreamSettingsAction) {
        switch action {
        case let .applyLive(settings, connectionId):
            applyLiveStreamSettings(settings, for: connectionId)
        case let .resetLive(connectionId, appId):
            resetLiveStreamSettings(for: connectionId, appId: appId)
        case let .resetLiveVideo(connectionId, appId):
            resetLiveVideoSettings(for: connectionId, appId: appId)
        case let .resetLiveAudio(connectionId, appId):
            resetLiveAudioSettings(for: connectionId, appId: appId)
        case let .saveLiveVideoForPc(connectionId, settings):
            saveLiveVideoSettingsForPc(connectionId: connectionId, settings: settings)
        case let .saveLiveVideoForGame(connectionId, appId, settings):
            saveLiveVideoSettingsForGame(connectionId: connectionId, appId: appId, settings: settings)
        case let .saveLiveAudioForPc(connectionId, settings):
            saveLiveAudioSettingsForPc(connectionId: connectionId, settings: settings)
        case let .saveLiveAudioForGame(connectionId, appId, settings):
            saveLiveAudioSettingsForGame(connectionId: connectionId, appId: appId, settings: settings)
        }
    }

    package func resetLiveStreamSettings(for connectionId: String, appId: String?) {
        let saved = screen.resolvedStreamSettings(connectionId: connectionId, appId: appId)
        applyLiveStreamSettings(saved, for: connectionId)
    }

    package func resetLiveVideoSettings(for connectionId: String, appId: String?) {
        let saved = screen.resolvedStreamSettings(connectionId: connectionId, appId: appId)
        var next = screen.playWindow.quickSettings
        next.videoSettings = saved.videoSettings
        applyLiveStreamSettings(next, for: connectionId)
    }

    package func resetLiveAudioSettings(for connectionId: String, appId: String?) {
        let saved = screen.resolvedStreamSettings(connectionId: connectionId, appId: appId)
        var next = screen.playWindow.quickSettings
        next.audioSettings = saved.audioSettings
        applyLiveStreamSettings(next, for: connectionId)
    }

    package func saveLiveVideoSettingsForGame(connectionId: String, appId: String, settings: StreamQuickSettings) {
        let parent = StreamSettingsCascade.effectiveParent(
            global: globalPreferences.state,
            pc: store.pcStreamOverride(for: connectionId)
        )
        let full = StreamSettingsOverride.diff(from: parent, to: settings)
        let existing = store.appStreamOverride(for: connectionId, appId: appId)
        store.setAppStreamOverride(existing.replacingVideo(from: full), for: connectionId, appId: appId)
        bumpOverrideRevisions()
    }

    package func saveLiveVideoSettingsForPc(connectionId: String, settings: StreamQuickSettings) {
        let full = StreamSettingsOverride.diff(from: globalPreferences.state, to: settings)
        let existing = store.pcStreamOverride(for: connectionId)
        store.setPcStreamOverride(existing.replacingVideo(from: full), for: connectionId)
        bumpOverrideRevisions()
    }

    package func saveLiveAudioSettingsForGame(connectionId: String, appId: String, settings: StreamQuickSettings) {
        let parent = StreamSettingsCascade.effectiveParent(
            global: globalPreferences.state,
            pc: store.pcStreamOverride(for: connectionId)
        )
        let full = StreamSettingsOverride.diff(from: parent, to: settings)
        let existing = store.appStreamOverride(for: connectionId, appId: appId)
        store.setAppStreamOverride(existing.replacingAudio(from: full), for: connectionId, appId: appId)
        bumpOverrideRevisions()
    }

    package func saveLiveAudioSettingsForPc(connectionId: String, settings: StreamQuickSettings) {
        let full = StreamSettingsOverride.diff(from: globalPreferences.state, to: settings)
        let existing = store.pcStreamOverride(for: connectionId)
        store.setPcStreamOverride(existing.replacingAudio(from: full), for: connectionId)
        bumpOverrideRevisions()
    }

    package func saveLiveSettingsForGame(connectionId: String, appId: String, settings: StreamQuickSettings) {
        let parent = StreamSettingsCascade.effectiveParent(
            global: globalPreferences.state,
            pc: store.pcStreamOverride(for: connectionId)
        )
        store.setAppStreamOverride(StreamSettingsOverride.diff(from: parent, to: settings), for: connectionId, appId: appId)
        bumpOverrideRevisions()
    }

    package func saveLiveSettingsForPc(connectionId: String, settings: StreamQuickSettings) {
        store.setPcStreamOverride(StreamSettingsOverride.diff(from: globalPreferences.state, to: settings), for: connectionId)
        bumpOverrideRevisions()
    }

    package func updateQuickSettings(_ settings: StreamQuickSettings, for connectionId: String) {
        saveLiveSettingsForPc(connectionId: connectionId, settings: settings)
        applyLiveStreamSettings(settings, for: connectionId)
    }

    // MARK: - Desktop Mode Preferences & Capability Gating

    package func clipboardSyncEnabled(for connectionId: String) -> Bool {
        store.clipboardSyncEnabled(for: connectionId)
    }

    package func setClipboardSyncEnabled(_ enabled: Bool, for connectionId: String) {
        store.setClipboardSyncEnabled(enabled, for: connectionId)
        screen.updateDesktopPreferences(connectionId: connectionId, clipboardSync: enabled)
    }

    package func swapCommandControl(for connectionId: String) -> Bool {
        if let cached = cachedSwapCommandControlByPc[connectionId] {
            return cached
        }
        let loaded = store.swapCommandControl(for: connectionId)
        cachedSwapCommandControlByPc[connectionId] = loaded
        return loaded
    }

    package func setSwapCommandControl(_ swap: Bool, for connectionId: String) {
        store.setSwapCommandControl(swap, for: connectionId)
        cachedSwapCommandControlByPc[connectionId] = swap
        onSwapCommandControlChanged(connectionId, swap)
        screen.updateDesktopPreferences(connectionId: connectionId, swapCommandControl: swap)
    }

    func clearHost(_ connectionId: String) {
        cachedSwapCommandControlByPc.removeValue(forKey: connectionId)
        bumpOverrideRevisions()
    }

    func migrateHost(from oldId: String, to newId: String) {
        guard oldId != newId else { return }
        if let cached = cachedSwapCommandControlByPc.removeValue(forKey: oldId),
           cachedSwapCommandControlByPc[newId] == nil
        {
            cachedSwapCommandControlByPc[newId] = cached
        }
        bumpOverrideRevisions()
    }

    package func makeMoonlightStreamConfig(hostId: String, settings: StreamQuickSettings) -> MoonlightStreamConfig {
        let metrics = screen.hostBridge.displayMetrics()
        return MoonlightStreamConfig.forScreenStream(
            displayWidth: metrics.width,
            displayHeight: metrics.height,
            displayRefreshHz: metrics.refreshHz,
            displaySupportsHdr10: metrics.supportsHdr10,
            supportsAv1Decode: hardwareCaps.supportsAv1HardwareDecode(),
            serverInfo: moonlight.hostFacts[hostId],
            quickSettings: settings,
            maxAudioChannels: audioOutputInfo.maxOutputChannels()
        )
    }

    package func hostCapabilityGate(for connectionId: String) -> StreamHostCapabilityGate {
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

    private func bumpOverrideRevisions() {
        connectionsStore.streamOverridesRevision &+= 1
        libraryStore.overridesRevision &+= 1
    }
}
