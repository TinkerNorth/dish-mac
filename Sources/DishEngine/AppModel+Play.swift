// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import Foundation

/// Notice emitted when playing an app on another screen auto-binds connected
/// unbound controllers while the card stays in view (D-91).
package struct PlayAutoBindNotice: Equatable, Sendable {
    package let connectionId: String
    package let pcName: String
    package let controllerNames: [String]
    package let slotIds: [String]

    package init(connectionId: String, pcName: String, controllerNames: [String], slotIds: [String]) {
        self.connectionId = connectionId
        self.pcName = pcName
        self.controllerNames = controllerNames
        self.slotIds = slotIds
    }
}

extension AppModel {
    func startScreenCoordinator() {
        bindScreenCoordinatorCallbacks()
        playTelemetryHudMode = playTelemetryPreferences.mode
        playTelemetryHudEnabled = playTelemetryPreferences.state
        screen.setTelemetryHudEnabled(playTelemetryHudEnabled)
        playTelemetryPreferences.statePublisher
            .sink { [weak self] enabled in
                guard let self else { return }
                let nextMode = playTelemetryPreferences.mode
                if playTelemetryHudMode != nextMode {
                    playTelemetryHudMode = nextMode
                }
                if playTelemetryHudEnabled != enabled {
                    playTelemetryHudEnabled = enabled
                }
                screen.setTelemetryHudEnabled(enabled)
            }
            .store(in: &cancellables)
        screen.onOpenPlayWindow = { [weak self] in
            self?.syncPlayPadChordMode()
        }
        screen.onClosePlayWindow = { [weak self] in
            self?.syncPlayPadChordMode()
        }
        screen.onPlaySessionModeChanged = { [weak self] in
            self?.syncPlayPadChordMode()
        }
        screen.start()
    }

    private func bindScreenCoordinatorCallbacks() {
        screen.onSoundEndedToast = { [weak self] message in
            self?.screenSoundEndedEvents.send(message)
        }
        screen.onCastTargetGone = { [weak self] notice in
            self?.castTargetGoneEvents.send(notice)
        }
        screen.onMoonlightStopRequested = { [weak self] hostId in
            self?.moonlight.stopScreenStream(hostId: hostId)
        }
        screen.onMoonlightLocalMuteChanged = { [weak self] hostId, muted in
            self?.moonlight.connections[hostId]?.mediaSession?.setMuted(muted)
        }
        configureDesktopVirtualMouseCallbacks()
        screen.globalStreamSettingsProvider = { [weak self] in
            self?.globalStreamPreferences.state ?? StreamQuickSettings()
        }
        screen.hostCapabilityGateProvider = { [weak self] id in
            self?.hostCapabilityGate(for: id) ?? .unrestricted
        }
        screen.onMoonlightReconfigureRequested = { [weak self] hostId, settings in
            guard let self else { return false }
            return await reconfigureMoonlightStream(hostId: hostId, settings: settings)
        }
        screen.moonlightTelemetryProvider = { [weak self] hostId in
            guard let self, let conn = moonlight.connections[hostId], let media = conn.mediaSession else { return nil }
            let rttMs = conn.controlRoundTripMs.map(Double.init)
            let summary = media.telemetrySnapshot(rttMs: rttMs)
            let perStage = media.perStageTelemetrySnapshot(renderUs: screen.frameMailbox.lastRenderUs)
            return (summary, perStage)
        }
    }

    func observeSettings() {
        settings.changes
            .sink { [weak self] _ in self?.gate.update(self?.settings.flags ?? ForwardingFlags()) }
            .store(in: &cancellables)
    }
}

/// Narrow `@Observable` slices and user intents for Protocol 6 screen, sound & apps (D-91, D-94).
package extension AppModel {

    // MARK: - Observable UI slices

    /// Per-PC `/api/screen` snapshots (no 1 Hz media telemetry churn).
    var screenSnapshots: [String: PcScreenSnapshot] {
        screen.snapshots
    }

    /// Remembered per-PC screen grants & last-seen apps for offline/connecting Play cards.
    var rememberedScreenGrants: [String: RememberedScreenGrant] {
        screen.rememberedGrants
    }

    /// PCs whose Play card remains visible for this launch even if revoked mid-run (D-91).
    var sessionVisiblePlayIds: Set<String> {
        screen.sessionVisiblePlayIds
    }

    /// Narrow non-1Hz ID of the PC currently shown in the Play window (`A34` `Showing here`).
    var playWindowOpenConnectionId: String? {
        screen.playWindowOpenConnectionId
    }

    /// Full structural state for the dedicated Play window (D-96).
    var playWindowFacts: PlayWindowFacts {
        screen.playWindow
    }

    /// Isolated 2 Hz live telemetry snapshot observed only by `PlayTelemetryHudLeaf` and `PcDetailPictureLeaf`.
    var playTelemetryHud: ScreenMediaTelemetry {
        screen.playTelemetry
    }

    /// Isolated 2 Hz D-95 14-field per-stage telemetry snapshot for `Full` Telemetry HUD mode.
    var playPerStageTelemetryHud: ScreenTelemetrySnapshot {
        screen.playPerStageTelemetry
    }

    /// Narrow sound-alone state for `MenuBarExtra` & Dock menu (D-94).
    var menuBarSoundFacts: MenuBarSoundFacts {
        screen.menuBarSound
    }

    /// Zero-copy NV12 frame mailbox rendered by `PictureSurfaceView`.
    var playFrameMailbox: ScreenFrameMailbox {
        screen.frameMailbox
    }

    /// Viewer tag held in memory for the running process.
    var heldScreenViewerTagHex: String? {
        screen.heldViewerTagHex
    }

    /// True while Dish holds an open Play window or PC sound alone (keeps Dish alive if main window closes).
    var holdsActivePlayOrSound: Bool {
        screen.playWindow.isOpen || screen.menuBarSound.isHoldingSoundAlone
    }

    /// True when quitting Dish needs to flush a `POST /api/screen` stop delta before exiting.
    var hasActiveScreenToFlushOnQuit: Bool {
        screen.hasActiveScreenToFlushOnQuit
    }

    /// Stops active local picture/sound and awaits the `POST /api/screen` write on quit.
    func flushScreenStopForQuit() async {
        await screen.flushStopForQuit()
    }

    // MARK: - Play & screen intents

    /// Play an app on a Satellite OR Moonlight/Sunshine/Apollo/Vibepollo/Wolf/Punktfunk PC,
    /// auto-binding connected unbound controllers (D-91, D-98) and triggering Wake-and-Play
    /// when the PC is offline with a known MAC (D-101).
    func playApp(connectionId: String, appId: String) {
        if let summary = connections.first(where: { $0.id == connectionId }),
           summary.live == .saved,
           normalizeMacAddress(summary.macAddress ?? store.macAddress(for: connectionId)) != nil
        {
            wakePc(connectionId: connectionId, thenPlayAppId: appId)
            return
        }
        launchPlayAppNow(connectionId: connectionId, appId: appId)
    }

    /// Launches `appId` directly without re-entering Wake-on-LAN (prevents MAC-P0-2 recursion).
    func launchPlayAppNow(connectionId: String, appId: String) {
        let bound = autoBindUnboundControllers(to: connectionId)
        if ConnectionHub.isMoonlight(connectionId) {
            Task { @MainActor [weak self] in
                await self?.playMoonlightApp(hostId: connectionId, appId: appId)
            }
            return
        }
        if let castTarget = selectedPlayDestinations[connectionId], !castTarget.isEmpty {
            emitAutoBindNotice(connectionId: connectionId, bound: bound)
            Task { @MainActor [weak self] in
                await self?.screen.playAppOnCast(connectionId: connectionId, appId: appId, targetId: castTarget)
            }
            return
        }
        let hasBoundPad = slots.contains { $0.isConnected && $0.boundConnectionId == connectionId }
        if screen.buildMultiStreamJoinPrompt(
            connectionId: connectionId,
            appId: appId,
            hasBoundGamepad: hasBoundPad
        ) != nil {
            Task { @MainActor [weak self] in
                guard let self else { return }
                if let prompt = await screen.prepareMultiStreamJoinPrompt(
                    connectionId: connectionId,
                    appId: appId,
                    hasBoundGamepad: hasBoundPad
                ) {
                    screen.presentMultiStreamJoinPrompt(prompt)
                }
            }
            return
        }
        let currentVideo = screen.snapshots[connectionId]?.state?.video ?? ScreenVideoPlace.none
        let cardStaysInView = currentVideo != ScreenVideoPlace.none && currentVideo != .selfDevice
        if cardStaysInView {
            emitAutoBindNotice(connectionId: connectionId, bound: bound)
        }
        Task { @MainActor [weak self] in
            await self?.screen.playApp(connectionId: connectionId, appId: appId)
        }
    }

    private func playMoonlightApp(hostId: String, appId: String) async {
        await screen.prepareForMoonlightPlay(hostId: hostId)
        moonlight.clearUserDisconnected(hostId)
        let apps = moonlight.hostApps[hostId] ?? []
        let appName = apps.first { $0.id == appId }?.title ?? (appId.isEmpty ? "Desktop" : appId)
        let resolved = screen.resolvedStreamSettings(connectionId: hostId, appId: appId)
        let config = makeMoonlightStreamConfig(hostId: hostId, settings: resolved)
        let pcName = connections.first { $0.id == hostId }.map { $0.name.isEmpty ? $0.address : $0.name } ?? hostId
        let switchable = apps.map { app -> ScreenApp in
            let isDesktop = app.title.lowercased().contains("desktop")
            return ScreenApp(id: app.id, kind: isDesktop ? .desktop : .game, name: app.title, hasArt: true, hdrSupported: app.hdrSupported)
        }
        screen.openMoonlightPlayWindow(MoonlightPlayContext(
            hostId: hostId,
            pcName: pcName,
            appId: appId,
            appName: appName,
            isDesktop: appName.lowercased().contains("desktop"),
            switchableApps: switchable,
            quickSettings: resolved
        ))
        moonlight.startScreenStream(
            hostId: hostId,
            appId: appId,
            appName: appName,
            config: config,
            frameMailbox: screen.frameMailbox
        )
    }

    private func makeMoonlightStreamConfig(hostId: String, settings: StreamQuickSettings) -> MoonlightStreamConfig {
        let metrics = screen.displayMetricsProvider()
        return MoonlightStreamConfig.forScreenStream(
            displayWidth: metrics.width,
            displayHeight: metrics.height,
            displayRefreshHz: metrics.refreshHz,
            displaySupportsHdr10: metrics.supportsHdr10,
            supportsAv1Decode: ScreenViewerProbe.supportsAv1HardwareDecode(),
            serverInfo: moonlight.hostFacts[hostId],
            quickSettings: settings,
            maxAudioChannels: ScreenAudioOutputUnit.probeMaxOutputChannels()
        )
    }

    private func reconfigureMoonlightStream(hostId: String, settings: StreamQuickSettings) async -> Bool {
        let metrics = screen.displayMetricsProvider()
        let serverInfo = moonlight.hostFacts[hostId]
        let config = MoonlightStreamConfig.forScreenStream(
            displayWidth: metrics.width,
            displayHeight: metrics.height,
            displayRefreshHz: metrics.refreshHz,
            displaySupportsHdr10: metrics.supportsHdr10,
            supportsAv1Decode: ScreenViewerProbe.supportsAv1HardwareDecode(),
            serverInfo: serverInfo,
            quickSettings: settings,
            maxAudioChannels: ScreenAudioOutputUnit.probeMaxOutputChannels()
        )
        return await moonlight.reconfigureScreenStream(
            hostId: hostId,
            config: config,
            frameMailbox: screen.frameMailbox
        )
    }

    /// Undo the most recent auto-bind from a Play action toast (D-91).
    func undoAutoBind(slotIds: [String]) {
        for slotId in slotIds {
            unbind(slotId: slotId)
        }
    }

    func showScreenHere(connectionId: String) {
        selectedPlayDestinations.removeValue(forKey: connectionId)
        _ = autoBindUnboundControllers(to: connectionId)
        let hasBoundPad = slots.contains { $0.isConnected && $0.boundConnectionId == connectionId }
        if screen.buildMultiStreamJoinPrompt(
            connectionId: connectionId,
            appId: nil,
            hasBoundGamepad: hasBoundPad
        ) != nil {
            Task { @MainActor [weak self] in
                guard let self else { return }
                if let prompt = await screen.prepareMultiStreamJoinPrompt(
                    connectionId: connectionId,
                    appId: nil,
                    hasBoundGamepad: hasBoundPad
                ) {
                    screen.presentMultiStreamJoinPrompt(prompt)
                }
            }
            return
        }
        Task { @MainActor [weak self] in
            await self?.screen.showHere(connectionId: connectionId)
        }
    }

    func showScreenOnCast(connectionId: String, targetId: String) {
        let bound = autoBindUnboundControllers(to: connectionId)
        emitAutoBindNotice(connectionId: connectionId, bound: bound)
        Task { @MainActor [weak self] in
            await self?.screen.showOnCast(connectionId: connectionId, targetId: targetId)
        }
    }

    func stopScreen(connectionId: String, alsoStopSoundHere: Bool = false) {
        if ConnectionHub.isMoonlight(connectionId) {
            screen.handlePlayWindowClosed()
            return
        }
        Task { @MainActor [weak self] in
            await self?.screen.stopPicture(connectionId: connectionId, alsoStopSoundHere: alsoStopSoundHere)
        }
    }

    func setScreenSoundHere(connectionId: String) {
        Task { @MainActor [weak self] in
            await self?.screen.setSoundHere(connectionId: connectionId)
        }
    }

    func setScreenSoundWithScreen(connectionId: String) {
        Task { @MainActor [weak self] in
            await self?.screen.setSoundWithScreen(connectionId: connectionId)
        }
    }

    func setScreenSoundOff(connectionId: String) {
        Task { @MainActor [weak self] in
            await self?.screen.setSoundOff(connectionId: connectionId)
        }
    }

    func setScreenSoundLocalMuted(_ muted: Bool) {
        screen.setLocalSoundMuted(muted)
    }

    func setAudioStreamPopoverOpen(_ open: Bool) {
        screen.setAudioStreamPopoverOpen(open)
    }

    func closeScreenApp(connectionId: String, appId: String, appName: String) {
        if ConnectionHub.isMoonlight(connectionId) {
            Task { @MainActor [weak self] in
                guard let self else { return }
                await moonlight.cancelActiveApp(hostId: connectionId)
                screen.closeMoonlightPlayWindow(hostId: connectionId)
            }
            return
        }
        Task { @MainActor [weak self] in
            await self?.screen.closeApp(connectionId: connectionId, appId: appId, appName: appName)
        }
    }

    func forceCloseScreenApp(connectionId: String, appId: String, appName: String) {
        if ConnectionHub.isMoonlight(connectionId) {
            closeScreenApp(connectionId: connectionId, appId: appId, appName: appName)
            return
        }
        Task { @MainActor [weak self] in
            await self?.screen.forceCloseApp(connectionId: connectionId, appId: appId, appName: appName)
        }
    }

    func dismissStillRunning(connectionId: String) {
        screen.dismissStillRunning(connectionId: connectionId)
    }

    func setPlayTelemetryHudEnabled(_ enabled: Bool) {
        playTelemetryPreferences.setEnabled(enabled)
    }

    func togglePlayTelemetryHud() {
        playTelemetryPreferences.cycleMode()
    }

    func setPlayTelemetryHudMode(_ mode: PlayTelemetryHudMode) {
        playTelemetryPreferences.setMode(mode)
    }

    func setScreenTargetsPolling(connectionId: String?) {
        screen.setTargetsPolling(connectionId: connectionId)
    }

    func cancelPendingPlayTilePress() {
        screen.cancelPendingTilePress()
    }

    func handlePlayWindowClosed() {
        screen.handlePlayWindowClosed()
    }

    func setPlayWindowVisibility(visible: Bool, miniaturized: Bool) {
        lifecycleState.playWindowVisible = visible
        lifecycleState.playWindowMiniaturized = miniaturized
        if !visible {
            lifecycleState.playWindowOccluded = false
        }
        syncPlayLifecycleEffects()
    }

    func setPlayWindowCallbacks(open: @escaping () -> Void, close: @escaping () -> Void) {
        screen.onOpenPlayWindow = { [weak self] in
            open()
            self?.syncPlayPadChordMode()
        }
        screen.onClosePlayWindow = { [weak self] in
            self?.syncPlayPadChordMode()
            close()
        }
    }

    func setScreenNowPlayingTitle(_ titleProvider: @escaping () -> String) {
        screen.nowPlayingTitleProvider = titleProvider
    }

    func setScreenDisplayMetricsProvider(_ provider: @escaping () -> ScreenDisplayMetrics) {
        screen.displayMetricsProvider = provider
    }

    func setRemoteClipboardHandler(_ handler: @escaping (String, String) -> Void) {
        screen.onRemoteClipboardReceived = handler
    }

    /// Lock-free per-stage telemetry snapshot for the active Protocol 6 screen stream (D-95).
    func screenTelemetrySnapshot() -> ScreenTelemetrySnapshot {
        screen.perStageTelemetrySnapshot()
    }

    // MARK: - Private helpers

    private func emitAutoBindNotice(connectionId: String, bound: [(id: String, name: String)]) {
        guard !bound.isEmpty else { return }
        let pcName = connections.first(where: { $0.id == connectionId }).map {
            $0.name.isEmpty ? $0.address : $0.name
        } ?? ""
        playAutoBoundEvents.send(PlayAutoBindNotice(
            connectionId: connectionId,
            pcName: pcName,
            controllerNames: bound.map(\.name),
            slotIds: bound.map(\.id)
        ))
    }

    internal func autoBindUnboundControllers(to connectionId: String) -> [(id: String, name: String)] {
        guard let summary = connections.first(where: { $0.id == connectionId }),
              summary.kind == .satellite || summary.kind == .moonlight else
        {
            return []
        }
        let used = summary.boundSlotIds.count + max(0, summary.otherSlots)
        let remaining = max(0, summary.maxControllers - used)
        guard remaining > 0 else { return [] }
        let unbound = slots.filter { $0.isConnected && $0.boundConnectionId == nil }
        guard !unbound.isEmpty else { return [] }
        var bound: [(id: String, name: String)] = []
        for slot in unbound.prefix(remaining) {
            bind(slotId: slot.id, connectionId: connectionId)
            if hub.bindings[resolveCurrentSlotId(slot.id)] == connectionId {
                bound.append((id: slot.id, name: slot.name))
            }
        }
        return bound
    }
}
