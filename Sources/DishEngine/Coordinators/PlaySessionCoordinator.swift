// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore

/// Pure decision for starting or showing a Play session on a PC (`MAC-28`).
/// Any PC this Mac holds no pairing key for (or whose link requires pairing or
/// whose security identity changed) offers Pair instead of launching and binding
/// free controllers.
enum PlayLaunchDecision: Equatable, Sendable {
    case pairFirst
    case wakeThenPlay
    case launchNow

    static func decide(
        record: PairingRecord,
        live: LinkState,
        identityChanged: Bool,
        hasMacAddress: Bool
    ) -> PlayLaunchDecision {
        if record != .paired || live.needsPairing || identityChanged {
            return .pairFirst
        }
        if live == .saved, hasMacAddress {
            return .wakeThenPlay
        }
        return .launchNow
    }
}

/// Layer-3 non-`@Observable` coordinator orchestrating Satellite & Moonlight Play
/// launches, auto-binding, Protocol 8 multi-stream joins/roster, Cast destination
/// handoff, and Play diagnostic recovery.
@MainActor
package final class PlaySessionCoordinator {

    private let runtime: EngineRuntime
    private let playSessionStore: PlaySessionStore
    private let connectionsStore: ConnectionsStore
    private let controllersStore: ControllersStore
    private let streamSettings: StreamSettingsCoordinator
    private let playInput: PlayInputCoordinator

    var onPairConnection: (String) -> Void = { _ in }
    var onWakePcThenPlay: (String, String) -> Void = { _, _ in }
    var onBindController: (String, String) -> Void = { _, _ in }
    var onUnbindController: (String) -> Void = { _ in }
    var onResolveSlotId: (String) -> String = { $0 }
    var onAutoBindNotice: (PlayAutoBindNotice) -> Void = { _ in }
    var onWindowClosed: () -> Void = {}
    var onWindowVisibilityChanged: (Bool, Bool) -> Void = { _, _ in }
    var onWindowOcclusionChanged: (Bool) -> Void = { _ in }
    var onDisplayMetricsUpdated: (ScreenDisplayMetrics) -> Void = { _ in }

    init(
        runtime: EngineRuntime,
        playSessionStore: PlaySessionStore,
        connectionsStore: ConnectionsStore,
        controllersStore: ControllersStore,
        streamSettings: StreamSettingsCoordinator,
        playInput: PlayInputCoordinator
    ) {
        self.runtime = runtime
        self.playSessionStore = playSessionStore
        self.connectionsStore = connectionsStore
        self.controllersStore = controllersStore
        self.streamSettings = streamSettings
        self.playInput = playInput
    }

    package func performPlay(_ action: PlaySurfaceAction) {
        switch action {
        case let .playApp(cid, appId): playApp(connectionId: cid, appId: appId)
        case let .showHere(cid): showScreenHere(connectionId: cid)
        case let .showOnCast(cid, targetId): showScreenOnCast(connectionId: cid, targetId: targetId)
        case let .stop(cid, alsoSound): stopScreen(connectionId: cid, alsoStopSoundHere: alsoSound)
        case let .setSoundHere(cid): setScreenSoundHere(connectionId: cid)
        case let .setSoundWithScreen(cid): setScreenSoundWithScreen(connectionId: cid)
        case let .setSoundOff(cid): setScreenSoundOff(connectionId: cid)
        case let .setLocalMuted(muted): runtime.screen.setLocalSoundMuted(muted)
        case let .setMoonlightMuted(muted, cid): setScreenSoundMutedForMoonlight(muted, connectionId: cid)
        case let .closeApp(cid, appId, name): closeScreenApp(connectionId: cid, appId: appId, appName: name)
        case let .forceCloseApp(cid, appId, name): forceCloseScreenApp(connectionId: cid, appId: appId, appName: name)
        case let .dismissStillRunning(cid): runtime.screen.dismissStillRunning(connectionId: cid)
        case .toggleSessionMode: playInput.togglePlaySessionMode()
        case let .setSessionMode(mode): playInput.setPlaySessionMode(mode)
        case let .setWindowVisibility(visible, min): onWindowVisibilityChanged(visible, min)
        case let .setWindowOcclusion(occluded): onWindowOcclusionChanged(occluded)
        case .windowClosed: onWindowClosed()
        case let .updateDisplayMetrics(metrics): onDisplayMetricsUpdated(metrics)
        case let .setAudioPopoverOpen(open): runtime.screen.setAudioStreamPopoverOpen(open)
        case let .setTargetsPolling(cid): runtime.screen.setTargetsPolling(connectionId: cid)
        case let .selectDestination(targetId, cid): selectPlayDestination(targetId, for: cid)
        case let .setCastOverlay(cid, mode): setCastOverlay(connectionId: cid, mode: mode)
        case .cancelPendingTilePress: runtime.screen.cancelPendingTilePress()
        case .dismissDiagnostic: runtime.screen.dismissDiagnosticHint()
        case .switchToH264: switchPlayToH264()
        }
    }

    package func performMultiStream(_ action: PlayMultiStreamAction) {
        switch action {
        case let .joinAttach(cid, displayId, appId): joinMultiStreamAttach(connectionId: cid, displayId: displayId, appId: appId)
        case let .joinPhysical(cid, displayId, appId): joinMultiStreamPhysical(connectionId: cid, displayId: displayId, appId: appId)
        case let .joinVirtual(cid, appId): joinMultiStreamVirtual(connectionId: cid, appId: appId)
        case let .joinTakeOver(cid, appId): joinMultiStreamTakeOver(connectionId: cid, appId: appId)
        case .dismissJoinPrompt: runtime.screen.dismissMultiStreamJoinPrompt()
        case .dismissConflict: runtime.screen.dismissMultiStreamConflict()
        case let .leave(cid, keepSound): leavePlayStream(connectionId: cid, keepSoundAlone: keepSound)
        case let .setAudioRouteV8(route, cid): setScreenAudioRouteV8(route, for: cid)
        case let .refreshRoster(cid): refreshMultiStreamRoster(connectionId: cid)
        case let .switchDisplay(cid, displayId): switchPlayDisplay(connectionId: cid, displayId: displayId)
        case let .setViewerInputPolicy(cid, sid, mode): setViewerInputPolicy(connectionId: cid, streamId: sid, mode: mode)
        case let .removeViewerStream(cid, sid): removeViewerStream(connectionId: cid, streamId: sid)
        case let .setRosterPanicMute(cid, muted): setRosterPanicMute(connectionId: cid, muted: muted)
        }
    }

    package func playApp(connectionId: String, appId: String) {
        switch playLaunchDecision(for: connectionId) {
        case .pairFirst:
            onPairConnection(connectionId)
            return
        case .wakeThenPlay:
            onWakePcThenPlay(connectionId, appId)
            return
        case .launchNow:
            launchPlayAppNow(connectionId: connectionId, appId: appId)
        }
    }

    package func launchPlayAppNow(connectionId: String, appId: String) {
        if playLaunchDecision(for: connectionId) == .pairFirst {
            onPairConnection(connectionId)
            return
        }
        let bound = autoBindUnboundControllers(to: connectionId)
        if ConnectionHub.isMoonlight(connectionId) {
            Task { @MainActor [weak self] in
                await self?.playMoonlightApp(hostId: connectionId, appId: appId)
            }
            return
        }
        if let castTarget = playSessionStore.overlay.selectedDestinations[connectionId], !castTarget.isEmpty {
            emitAutoBindNotice(connectionId: connectionId, bound: bound)
            Task { @MainActor [weak self] in
                await self?.runtime.screen.playAppOnCast(connectionId: connectionId, appId: appId, targetId: castTarget)
            }
            return
        }
        let hasBoundPad = controllersStore.slots.contains { $0.isConnected && $0.boundConnectionId == connectionId }
        if runtime.screen.buildMultiStreamJoinPrompt(
            connectionId: connectionId,
            appId: appId,
            hasBoundGamepad: hasBoundPad
        ) != nil {
            presentJoinPromptAsync(connectionId: connectionId, appId: appId, hasBoundPad: hasBoundPad)
            return
        }
        let currentVideo = runtime.screen.snapshots[connectionId]?.state?.video ?? ScreenVideoPlace.none
        if currentVideo != ScreenVideoPlace.none, currentVideo != .selfDevice {
            emitAutoBindNotice(connectionId: connectionId, bound: bound)
        }
        Task { @MainActor [weak self] in
            await self?.runtime.screen.playApp(connectionId: connectionId, appId: appId)
        }
    }

    package func showScreenHere(connectionId: String) {
        if playLaunchDecision(for: connectionId) == .pairFirst {
            onPairConnection(connectionId)
            return
        }
        playSessionStore.overlay.selectedDestinations.removeValue(forKey: connectionId)
        _ = autoBindUnboundControllers(to: connectionId)
        let hasBoundPad = controllersStore.slots.contains { $0.isConnected && $0.boundConnectionId == connectionId }
        if runtime.screen.buildMultiStreamJoinPrompt(
            connectionId: connectionId,
            appId: nil,
            hasBoundGamepad: hasBoundPad
        ) != nil {
            presentJoinPromptAsync(connectionId: connectionId, appId: nil, hasBoundPad: hasBoundPad)
            return
        }
        Task { @MainActor [weak self] in
            await self?.runtime.screen.showHere(connectionId: connectionId)
        }
    }

    package func showScreenOnCast(connectionId: String, targetId: String) {
        if playLaunchDecision(for: connectionId) == .pairFirst {
            onPairConnection(connectionId)
            return
        }
        let bound = autoBindUnboundControllers(to: connectionId)
        emitAutoBindNotice(connectionId: connectionId, bound: bound)
        Task { @MainActor [weak self] in
            await self?.runtime.screen.showOnCast(connectionId: connectionId, targetId: targetId)
        }
    }

    package func stopScreen(connectionId: String, alsoStopSoundHere: Bool = false) {
        if ConnectionHub.isMoonlight(connectionId) {
            runtime.screen.handlePlayWindowClosed()
            return
        }
        Task { @MainActor [weak self] in
            await self?.runtime.screen.stopPicture(connectionId: connectionId, alsoStopSoundHere: alsoStopSoundHere)
        }
    }

    package func setScreenSoundHere(connectionId: String) {
        Task { @MainActor [weak self] in await self?.runtime.screen.setSoundHere(connectionId: connectionId) }
    }

    package func setScreenSoundWithScreen(connectionId: String) {
        Task { @MainActor [weak self] in await self?.runtime.screen.setSoundWithScreen(connectionId: connectionId) }
    }

    package func setScreenSoundOff(connectionId: String) {
        Task { @MainActor [weak self] in await self?.runtime.screen.setSoundOff(connectionId: connectionId) }
    }

    package func setScreenSoundMutedForMoonlight(_ muted: Bool, connectionId: String) {
        guard ConnectionHub.isMoonlight(connectionId) else { return }
        runtime.screen.setLocalSoundMuted(muted)
    }

    package func closeScreenApp(connectionId: String, appId: String, appName: String) {
        if ConnectionHub.isMoonlight(connectionId) {
            Task { @MainActor [weak self] in
                guard let self else { return }
                await runtime.moonlight.cancelActiveApp(hostId: connectionId)
                runtime.screen.closeMoonlightPlayWindow(hostId: connectionId)
            }
            return
        }
        Task { @MainActor [weak self] in
            await self?.runtime.screen.closeApp(connectionId: connectionId, appId: appId, appName: appName)
        }
    }

    package func forceCloseScreenApp(connectionId: String, appId: String, appName: String) {
        if ConnectionHub.isMoonlight(connectionId) {
            closeScreenApp(connectionId: connectionId, appId: appId, appName: appName)
            return
        }
        Task { @MainActor [weak self] in
            await self?.runtime.screen.forceCloseApp(connectionId: connectionId, appId: appId, appName: appName)
        }
    }

    package func undoAutoBind(slotIds: [String]) {
        for slotId in slotIds {
            onUnbindController(slotId)
        }
    }

    package func setPlayTelemetryHudEnabled(_ enabled: Bool) {
        runtime.prefs.playTelemetry.setEnabled(enabled)
    }

    package func togglePlayTelemetryHud() {
        runtime.prefs.playTelemetry.cycleMode()
    }

    package func setPlayTelemetryHudMode(_ mode: PlayTelemetryHudMode) {
        runtime.prefs.playTelemetry.setMode(mode)
    }

    func reconfigureMoonlightStream(hostId: String, settings: StreamQuickSettings) async -> Bool {
        let config = streamSettings.makeMoonlightStreamConfig(hostId: hostId, settings: settings)
        return await runtime.moonlight.reconfigureScreenStream(
            hostId: hostId,
            config: config,
            frameMailbox: runtime.screen.frameMailbox
        )
    }

    func clearHost(_ connectionId: String) {
        playSessionStore.overlay.selectedDestinations.removeValue(forKey: connectionId)
    }

    func migrateHost(from oldId: String, to newId: String) {
        guard oldId != newId else { return }
        if let dest = playSessionStore.overlay.selectedDestinations.removeValue(forKey: oldId),
           playSessionStore.overlay.selectedDestinations[newId] == nil
        {
            playSessionStore.overlay.selectedDestinations[newId] = dest
        }
    }
}

package extension PlaySessionCoordinator {

    func joinMultiStreamAttach(connectionId: String, displayId: String, appId: String?) {
        _ = autoBindUnboundControllers(to: connectionId)
        let hasBoundPad = controllersStore.slots.contains { $0.isConnected && $0.boundConnectionId == connectionId }
        Task { @MainActor [weak self] in
            await self?.runtime.screen.joinMultiStreamAttach(
                connectionId: connectionId,
                displayId: displayId,
                appId: appId,
                hasBoundGamepad: hasBoundPad
            )
        }
    }

    func joinMultiStreamPhysical(connectionId: String, displayId: String, appId: String?) {
        _ = autoBindUnboundControllers(to: connectionId)
        Task { @MainActor [weak self] in
            await self?.runtime.screen.joinMultiStreamPhysical(connectionId: connectionId, displayId: displayId, appId: appId)
        }
    }

    func joinMultiStreamVirtual(connectionId: String, appId: String?) {
        _ = autoBindUnboundControllers(to: connectionId)
        Task { @MainActor [weak self] in
            await self?.runtime.screen.joinMultiStreamVirtual(connectionId: connectionId, appId: appId)
        }
    }

    func joinMultiStreamTakeOver(connectionId: String, appId: String?) {
        _ = autoBindUnboundControllers(to: connectionId)
        Task { @MainActor [weak self] in
            await self?.runtime.screen.joinMultiStreamTakeOver(connectionId: connectionId, appId: appId)
        }
    }

    func leavePlayStream(connectionId: String, keepSoundAlone: Bool = false) {
        if ConnectionHub.isMoonlight(connectionId) {
            runtime.screen.handlePlayWindowClosed()
            return
        }
        Task { @MainActor [weak self] in
            await self?.runtime.screen.leaveStream(connectionId: connectionId, keepSoundAlone: keepSoundAlone)
        }
    }

    func setScreenAudioRouteV8(_ route: MultiStreamAudioRoute, for connectionId: String) {
        Task { @MainActor [weak self] in
            await self?.runtime.screen.setAudioRouteV8(connectionId: connectionId, route: route)
        }
    }

    func refreshMultiStreamRoster(connectionId: String) {
        Task { @MainActor [weak self] in await self?.runtime.screen.refreshMultiStreamRoster(connectionId: connectionId) }
    }

    func switchPlayDisplay(connectionId: String, displayId: String) {
        Task { @MainActor [weak self] in
            await self?.runtime.screen.switchActiveDisplay(connectionId: connectionId, displayId: displayId)
        }
    }

    func setViewerInputPolicy(connectionId: String, streamId: UInt32, mode: StreamInputControlMode) {
        Task { @MainActor [weak self] in
            await self?.runtime.screen.setViewerInputPolicy(connectionId: connectionId, streamId: streamId, mode: mode)
        }
    }

    func removeViewerStream(connectionId: String, streamId: UInt32) {
        Task { @MainActor [weak self] in
            await self?.runtime.screen.removeViewerStream(connectionId: connectionId, streamId: streamId)
        }
    }

    func setRosterPanicMute(connectionId: String, muted: Bool) {
        Task { @MainActor [weak self] in
            await self?.runtime.screen.setRosterPanicMute(connectionId: connectionId, muted: muted)
        }
    }

    func setCastOverlay(connectionId: String, mode: ScreenCastOverlayMode) {
        Task { @MainActor [weak self] in await self?.runtime.screen.setCastOverlay(connectionId: connectionId, mode: mode) }
    }

    func selectPlayDestination(_ targetId: String?, for connectionId: String) {
        if let targetId, !targetId.isEmpty {
            playSessionStore.overlay.selectedDestinations[connectionId] = targetId
            let state = runtime.screen.snapshots[connectionId]?.state
            if state?.video != nil, state?.video != ScreenVideoPlace.none {
                showScreenOnCast(connectionId: connectionId, targetId: targetId)
            }
        } else {
            playSessionStore.overlay.selectedDestinations.removeValue(forKey: connectionId)
            let state = runtime.screen.snapshots[connectionId]?.state
            if let video = state?.video, video != ScreenVideoPlace.none, video != .selfDevice {
                showScreenHere(connectionId: connectionId)
            }
        }
    }

    func switchPlayToH264() {
        Task { @MainActor [weak self] in await self?.runtime.screen.switchToH264AfterDecoderFailure() }
    }
}

private extension PlaySessionCoordinator {

    func playLaunchDecision(for connectionId: String) -> PlayLaunchDecision {
        let all = connectionsStore.connections + connectionsStore.discoveredConnections
        guard let summary = all.first(where: { $0.id == connectionId || $0.alternateIds.contains(connectionId) }) else {
            return .launchNow
        }
        let hasMac = normalizeMacAddress(
            summary.macAddress
                ?? runtime.store.macAddress(for: connectionId)
                ?? runtime.store.macAddress(for: summary.id)
        ) != nil
        return PlayLaunchDecision.decide(
            record: summary.record,
            live: summary.live,
            identityChanged: summary.identityChanged,
            hasMacAddress: hasMac
        )
    }

    func presentJoinPromptAsync(connectionId: String, appId: String?, hasBoundPad: Bool) {
        Task { @MainActor [weak self] in
            guard let self else { return }
            if let prompt = await runtime.screen.prepareMultiStreamJoinPrompt(
                connectionId: connectionId,
                appId: appId,
                hasBoundGamepad: hasBoundPad
            ) {
                runtime.screen.presentMultiStreamJoinPrompt(prompt)
            }
        }
    }

    func playMoonlightApp(hostId: String, appId: String) async {
        await runtime.screen.prepareForMoonlightPlay(hostId: hostId)
        runtime.moonlight.clearUserDisconnected(hostId)
        let apps = runtime.moonlight.hostApps[hostId] ?? []
        let appName = apps.first { $0.id == appId }?.title ?? (appId.isEmpty ? "Desktop" : appId)
        let resolved = runtime.screen.resolvedStreamSettings(connectionId: hostId, appId: appId)
        let config = streamSettings.makeMoonlightStreamConfig(hostId: hostId, settings: resolved)
        let pcName = connectionsStore.connections.first { $0.id == hostId }
            .map { $0.name.isEmpty ? $0.address : $0.name } ?? hostId
        let switchable = apps.map { app -> ScreenApp in
            let isDesktop = app.title.lowercased().contains("desktop")
            return ScreenApp(id: app.id, kind: isDesktop ? .desktop : .game, name: app.title, hasArt: true, hdrSupported: app.hdrSupported)
        }
        runtime.screen.openMoonlightPlayWindow(MoonlightPlayContext(
            hostId: hostId,
            pcName: pcName,
            appId: appId,
            appName: appName,
            isDesktop: appName.lowercased().contains("desktop"),
            switchableApps: switchable,
            quickSettings: resolved
        ))
        runtime.moonlight.startScreenStream(
            hostId: hostId,
            appId: appId,
            appName: appName,
            config: config,
            frameMailbox: runtime.screen.frameMailbox
        )
    }

    func emitAutoBindNotice(connectionId: String, bound: [(id: String, name: String)]) {
        guard !bound.isEmpty else { return }
        let pcName = connectionsStore.connections.first(where: { $0.id == connectionId }).map {
            $0.name.isEmpty ? $0.address : $0.name
        } ?? ""
        onAutoBindNotice(PlayAutoBindNotice(
            connectionId: connectionId,
            pcName: pcName,
            controllerNames: bound.map(\.name),
            slotIds: bound.map(\.id)
        ))
    }

    func autoBindUnboundControllers(to connectionId: String) -> [(id: String, name: String)] {
        guard let summary = connectionsStore.connections.first(where: { $0.id == connectionId }),
              summary.kind == .satellite || summary.kind == .moonlight else
        {
            return []
        }
        let used = summary.boundSlotIds.count + max(0, summary.otherSlots)
        let remaining = max(0, summary.maxControllers - used)
        guard remaining > 0 else { return [] }
        let unbound = controllersStore.slots.filter { $0.isConnected && $0.boundConnectionId == nil }
        guard !unbound.isEmpty else { return [] }
        var bound: [(id: String, name: String)] = []
        for slot in unbound.prefix(remaining) {
            onBindController(slot.id, connectionId)
            if runtime.hub.bindings[onResolveSlotId(slot.id)] == connectionId {
                bound.append((id: slot.id, name: slot.name))
            }
        }
        return bound
    }
}
