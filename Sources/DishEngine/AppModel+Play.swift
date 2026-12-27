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
        screen.onSoundEndedToast = { [weak self] message in
            self?.screenSoundEndedEvents.send(message)
        }
        screen.setTelemetryHudEnabled(playTelemetryHudEnabled)
        playTelemetryPreferences.statePublisher
            .sink { [weak self] enabled in
                guard let self else { return }
                if playTelemetryHudEnabled != enabled {
                    playTelemetryHudEnabled = enabled
                }
                screen.setTelemetryHudEnabled(enabled)
            }
            .store(in: &cancellables)
        screen.start()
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

    /// Play an app on a Satellite PC, auto-binding connected unbound controllers (D-91).
    func playApp(connectionId: String, appId: String) {
        let bound = autoBindUnboundControllers(to: connectionId)
        let currentVideo = screen.snapshots[connectionId]?.state?.video ?? ScreenVideoPlace.none
        let cardStaysInView = currentVideo != ScreenVideoPlace.none && currentVideo != .selfDevice
        if cardStaysInView {
            emitAutoBindNotice(connectionId: connectionId, bound: bound)
        }
        Task { @MainActor [weak self] in
            await self?.screen.playApp(connectionId: connectionId, appId: appId)
        }
    }

    /// Undo the most recent auto-bind from a Play action toast (D-91).
    func undoAutoBind(slotIds: [String]) {
        for slotId in slotIds {
            unbind(slotId: slotId)
        }
    }

    func showScreenHere(connectionId: String) {
        _ = autoBindUnboundControllers(to: connectionId)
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

    func closeScreenApp(connectionId: String, appId: String, appName: String) {
        Task { @MainActor [weak self] in
            await self?.screen.closeApp(connectionId: connectionId, appId: appId, appName: appName)
        }
    }

    func forceCloseScreenApp(connectionId: String, appId: String, appName: String) {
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
        playTelemetryPreferences.setEnabled(!playTelemetryHudEnabled)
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
        screen.setPlayWindowVisibility(visible: visible, miniaturized: miniaturized)
    }

    func setPlayWindowCallbacks(open: @escaping () -> Void, close: @escaping () -> Void) {
        screen.onOpenPlayWindow = open
        screen.onClosePlayWindow = close
    }

    func setScreenNowPlayingTitle(_ titleProvider: @escaping () -> String) {
        screen.nowPlayingTitleProvider = titleProvider
    }

    func setScreenDisplayMetricsProvider(_ provider: @escaping () -> ScreenDisplayMetrics) {
        screen.displayMetricsProvider = provider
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

    private func autoBindUnboundControllers(to connectionId: String) -> [(id: String, name: String)] {
        guard let summary = connections.first(where: { $0.id == connectionId }),
              summary.kind == .satellite else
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
