// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore

/// Multi-stream, Cast, stream-settings, diagnostics, and Play-window lifecycle
/// forwarding methods on `ScreenCoordinator`.
package extension ScreenCoordinator {

    // MARK: - Protocol 8 multi-stream & Cast

    func buildMultiStreamJoinPrompt(
        connectionId id: String,
        appId: String?,
        hasBoundGamepad: Bool,
        displaysResponse: MultiStreamDisplaysResponse? = nil
    ) -> MultiStreamJoinPrompt? {
        let conn = driver.wifi.connections[id]
        let pcName = conn.map { $0.server.name.isEmpty ? $0.server.ip : $0.server.name } ?? id
        return driver.multiStream.buildJoinPrompt(
            connectionId: id,
            pcName: pcName,
            snapshot: snapshots[id],
            appId: appId,
            hasBoundGamepad: hasBoundGamepad,
            displaysResponse: displaysResponse
        )
    }

    func prepareMultiStreamJoinPrompt(
        connectionId id: String,
        appId: String?,
        hasBoundGamepad: Bool
    ) async -> MultiStreamJoinPrompt? {
        guard buildMultiStreamJoinPrompt(connectionId: id, appId: appId, hasBoundGamepad: hasBoundGamepad) != nil else {
            return nil
        }
        let reply = await restGateway.fetchScreenDisplays(for: id)
        return buildMultiStreamJoinPrompt(
            connectionId: id, appId: appId, hasBoundGamepad: hasBoundGamepad, displaysResponse: reply?.response
        )
    }

    func presentMultiStreamJoinPrompt(_ prompt: MultiStreamJoinPrompt) {
        driver.multiStream.conflictNotice = nil
        driver.multiStream.activeJoinPrompt = prompt
        driver.syncPublishedOutputs()
    }

    func dismissMultiStreamJoinPrompt() {
        driver.multiStream.activeJoinPrompt = nil
        driver.syncPublishedOutputs()
    }

    func dismissMultiStreamConflict() {
        driver.multiStream.conflictNotice = nil
        driver.syncPublishedOutputs()
        if playWindow.multiStreamConflict != nil {
            mutatePlayWindow { $0.multiStreamConflict = nil }
        }
    }

    func joinMultiStreamAttach(connectionId id: String, displayId: String, appId: String?, hasBoundGamepad: Bool) async {
        let (resolved, metrics) = await prepareMultiStreamCreate(connectionId: id, appId: appId)
        let req = driver.multiStream.makeAttachRequest(
            displayId: displayId,
            hasBoundGamepad: hasBoundGamepad,
            resolved: resolved,
            metrics: metrics,
            viewer: driver.mediaHost.viewerDescriptor(metrics: metrics)
        )
        await driver.writeHandler.sendCreateStream(connectionId: id, request: req, resolved: resolved)
    }

    func joinMultiStreamPhysical(connectionId id: String, displayId: String, appId: String?) async {
        let (resolved, metrics) = await prepareMultiStreamCreate(connectionId: id, appId: appId)
        let req = driver.multiStream.makePhysicalRequest(
            displayId: displayId,
            appId: appId,
            resolved: resolved,
            metrics: metrics,
            viewer: driver.mediaHost.viewerDescriptor(metrics: metrics)
        )
        await driver.writeHandler.sendCreateStream(connectionId: id, request: req, resolved: resolved)
    }

    func joinMultiStreamVirtual(connectionId id: String, appId: String?) async {
        let (resolved, metrics) = await prepareMultiStreamCreate(connectionId: id, appId: appId)
        let req = driver.multiStream.makeVirtualRequest(
            appId: appId,
            resolved: resolved,
            metrics: metrics,
            viewer: driver.mediaHost.viewerDescriptor(metrics: metrics)
        )
        await driver.writeHandler.sendCreateStream(connectionId: id, request: req, resolved: resolved)
    }

    func joinMultiStreamTakeOver(connectionId id: String, appId: String?) async {
        let (resolved, metrics) = await prepareMultiStreamCreate(connectionId: id, appId: appId)
        let req = driver.multiStream.makeTakeOverRequest(
            appId: appId,
            resolved: resolved,
            metrics: metrics,
            viewer: driver.mediaHost.viewerDescriptor(metrics: metrics)
        )
        await driver.writeHandler.sendCreateStream(connectionId: id, request: req, resolved: resolved)
    }

    func leaveStream(connectionId id: String, keepSoundAlone: Bool = false) async {
        guard driver.multiStream.activeV8Streams[id] != nil else {
            await stopPicture(connectionId: id, alsoStopSoundHere: !keepSoundAlone)
            return
        }
        _ = driver.multiStream.seedState(
            for: id, snapshot: snapshots[id]?.state, screenGranted: snapshots[id]?.access.screenGranted ?? true
        )
        await driver.multiStream.dispatch(.leaveRequested(keepSoundAlone: keepSoundAlone), for: id, executor: driver)
        await refresh(connectionId: id)
    }

    func setAudioRouteV8(connectionId id: String, route: MultiStreamAudioRoute) async {
        if let v8Id = driver.multiStream.activeV8Streams[id]?.streamId ?? driver.activeStreamId(for: id),
           snapshots[id]?.state?.multiStream?.enabled == true
        {
            driver.audioRoute.userLocalSoundMuted = false
            driver.mediaHost.setLocalAudioMuted(false)
            let reply = await restGateway.patchScreenStream(
                for: id, streamId: v8Id, request: PatchStreamRequest(audio: CreateStreamAudioRequest(route: route))
            )
            if reply?.ok == true {
                let updated = driver.multiStream.updateStreamFromPatch(reply, for: id, fallbackStreamId: v8Id, route: route)
                if activeMediaConnectionId == id, let session = activeSession {
                    let channels = reply?.audioChannels ?? updated?.audioChannels ?? ScreenMediaConstants.audioChannels
                    session.updateAudioTrack(enabled: route != .pcOnly && route != .off, channels: channels)
                }
                await refresh(connectionId: id)
                driver.updatePlayWindowAndMenuBar()
                return
            }
        }
        switch route {
        case .withStream, .both: await setSoundWithScreen(connectionId: id)
        case .deviceOnly: await setSoundHere(connectionId: id)
        case .pcOnly, .off: await setSoundOff(connectionId: id)
        }
    }

    func switchActiveDisplay(connectionId id: String, displayId: String) async {
        guard let sid = driver.multiStream.activeV8Streams[id]?.streamId ?? driver.activeStreamId(for: id) else { return }
        let reply = await restGateway.patchScreenStream(
            for: id, streamId: sid, request: PatchStreamRequest(displaySource: .attach(displayId: displayId))
        )
        if let updated = reply?.stream {
            driver.multiStream.updateDisplayId(displayId, details: updated, streamId: sid, for: id)
            driver.updatePlayWindowAndMenuBar()
        }
        if reply?.ok == true {
            await refresh(connectionId: id)
        }
    }

    func refreshMultiStreamRoster(connectionId id: String) async {
        guard let reply = await restGateway.fetchScreenStreams(for: id), let body = reply.response else { return }
        if var snap = snapshots[id] {
            driver.multiStream.applyRosterBody(body, to: &snap)
            snapshots[id] = snap
            driver.updatePlayWindowAndMenuBar()
        }
    }

    func setViewerInputPolicy(connectionId id: String, streamId: UInt32, mode: StreamInputControlMode) async {
        if (await restGateway.setStreamInputPolicy(for: id, streamId: streamId, mode: mode))?.ok == true {
            await refreshMultiStreamRoster(connectionId: id)
            await refresh(connectionId: id)
        }
    }

    func removeViewerStream(connectionId id: String, streamId: UInt32) async {
        if (await restGateway.deleteScreenStream(for: id, streamId: streamId, stopApp: false))?.ok == true {
            await refreshMultiStreamRoster(connectionId: id)
            await refresh(connectionId: id)
        }
    }

    func setRosterPanicMute(connectionId id: String, muted: Bool) async {
        if (await restGateway.setRosterPanicMute(for: id, muted: muted))?.ok == true {
            await refreshMultiStreamRoster(connectionId: id)
            await refresh(connectionId: id)
        }
    }

    func setCastOverlay(connectionId id: String, mode: ScreenCastOverlayMode) async {
        if await driver.castController.setCastOverlay(connectionId: id, mode: mode) {
            var snap = snapshots[id] ?? PcScreenSnapshot(connectionId: id)
            snap.castOverlayMode = mode
            snapshots[id] = snap
        }
    }

    func setTargetsPolling(connectionId id: String?) {
        driver.castController.setTargetsPolling(connectionId: id) { [weak self] cid, body in
            self?.driver.writeHandler.applyTargetsResponse(body, for: cid)
        }
    }

    // MARK: - Stream settings, diagnostics & lifecycle

    func resolvedStreamSettings(connectionId id: String, appId: String?) -> StreamQuickSettings {
        driver.reconfigurator.resolvedStreamSettings(connectionId: id, appId: appId, global: hostBridge.globalStreamSettings())
    }

    func setSessionMode(connectionId id: String, mode: ScreenSessionMode) async {
        driver.reconfigurator.sessionModeOverrides[id] = mode
        if driver.activeMoonlightContext?.hostId == id {
            mutatePlayWindow { $0.sessionMode = mode }
            return
        }
        driver.wifi.connections[id]?.sendSessionMode(SessionModePacket(mode: mode, reason: .userOverride))
        await driver.sendWrite(connectionId: id, delta: ScreenWriteDelta(sessionMode: mode.rawValue), openPlayWindowOnSelfVideo: false)
    }

    func applyLiveQuickSettings(connectionId id: String, settings: StreamQuickSettings) async {
        let previous = driver.reconfigurator.liveSessionQuickSettings ?? playWindow.quickSettings
        let isMoon = driver.activeMoonlightContext?.hostId == id
        let path = StreamQuickSettings.liveReconfigurePath(from: previous, to: settings, isMoonlight: isMoon)
        driver.reconfigurator.liveSessionQuickSettings = settings
        driver.reconfigurator.liveReconfigureHelperNote = nil
        frameMailbox.pacingMode = settings.pacingMode
        mutatePlayWindow {
            $0.quickSettings = settings
            $0.liveReconfigureHelperNote = nil
        }
        if settings.sessionMode != previous.sessionMode {
            let isDesktop = isMoon ? (driver.activeMoonlightContext?.isDesktop == true) : playWindow.isDesktop
            let nextMode = driver.reconfigurator.applyLiveSessionModeChange(
                connectionId: id,
                mode: settings.sessionMode,
                isDesktop: isDesktop,
                sendModePacket: isMoon ? nil : { [weak self] pkt in self?.driver.wifi.connections[id]?.sendSessionMode(pkt) }
            )
            mutatePlayWindow { $0.sessionMode = nextMode }
        }
        if isMoon {
            await applyMoonlightLiveQuickSettings(hostId: id, settings: settings, path: path)
            return
        }
        guard activeMediaConnectionId == id || activePlaySession == .satellite(connectionId: id) else {
            driver.updatePlayWindowAndMenuBar()
            return
        }
        let changedChroma: ScreenChromaSubsampling? = settings.color != previous.color
            ? (settings.color == .yuv444 ? .yuv444 : .yuv420)
            : nil
        await driver.writeHandler.applySatelliteLiveSettings(
            connectionId: id,
            settings: settings,
            path: path,
            changedChroma: changedChroma
        )
    }

    func applyQuickSettings(connectionId id: String, settings: StreamQuickSettings) async {
        driver.reconfigurator.persistPcSettings(settings, global: hostBridge.globalStreamSettings(), for: id)
        if activeMediaConnectionId == id || driver.activeMoonlightContext?.hostId == id {
            await applyLiveQuickSettings(connectionId: id, settings: settings)
        } else {
            driver.updatePlayWindowAndMenuBar()
        }
    }

    func dismissDiagnosticHint() {
        guard let dismissed = driver.closeAndWatch.diagnostics.dismiss(currentStreamId: activeSession?.streamId ?? 0) else { return }
        driver.setActiveDiagnostic(nil)
        if case .decoderFallbackFailed = dismissed, case let .satellite(satId) = activePlaySession {
            Task { @MainActor [weak self] in
                await self?.stopPicture(connectionId: satId, alsoStopSoundHere: false)
                self?.driver.closePlayWindowUI()
            }
        }
    }

    func switchToH264AfterDecoderFailure() async {
        guard let cid = activePlaySession.connectionId else { return }
        var next = driver.reconfigurator.liveSessionQuickSettings ?? playWindow.quickSettings
        next.codec = .h264
        driver.resetDiagnosticsForNewStream()
        await applyLiveQuickSettings(connectionId: cid, settings: next)
    }

    func handlePlayWindowClosed() {
        driver.mediaHost.displayWake.setWindowState(visible: false, miniaturized: false)
        switch activePlaySession {
        case let .moonlight(moon):
            activePlaySession = .none
            driver.audioRoute.userLocalSoundMuted = false
            driver.reconfigurator.liveSessionQuickSettings = nil
            driver.setActiveDiagnostic(nil)
            mutatePlayWindow { $0.isOpen = false }
            driver.reconcileTelemetryTicker()
            hostBridge.stopMoonlightStream(hostId: moon.hostId)
        case let .satellite(id):
            activePlaySession = .none
            driver.setActiveDiagnostic(nil)
            mutatePlayWindow { $0.isOpen = false }
            Task { @MainActor [weak self] in await self?.leaveStream(connectionId: id, keepSoundAlone: false) }
        case .none:
            guard let id = playWindow.connectionId else { return }
            mutatePlayWindow { $0.isOpen = false }
            Task { @MainActor [weak self] in await self?.leaveStream(connectionId: id, keepSoundAlone: false) }
        }
    }

    func prepareForMoonlightPlay(hostId: String) async {
        await driver.mediaOrchestrator.stopActivePlaySessionIfNeeded(exceptConnectionId: hostId)
    }

    func openMoonlightPlayWindow(_ context: MoonlightPlayContext) {
        driver.mediaOrchestrator.releaseResidualSatelliteVideoBeforeMoonlight()
        activePlaySession = .moonlight(context)
        driver.audioRoute.userLocalSoundMuted = false
        driver.reconfigurator.resetLiveState(for: context.quickSettings)
        driver.resetDiagnosticsForNewStream()
        frameMailbox.pacingMode = context.quickSettings.pacingMode
        applyProjectedPlayWindow(ScreenPlayWindowProjector.makeInitialMoonlightFacts(
            context: context,
            sessionModeOverride: driver.reconfigurator.sessionModeOverrides[context.hostId],
            hostCapabilities: hostBridge.hostCapabilityGate(for: context.hostId),
            displayMetrics: hostBridge.displayMetrics(),
            clipboardSyncEnabled: driver.grants.clipboardSyncEnabled(for: context.hostId),
            swapCommandControl: driver.grants.swapCommandControl(for: context.hostId)
        ))
        driver.mediaHost.displayWake.setReceivingPicture(true)
        hostBridge.handleScreenEvent(.openPlayWindow)
        driver.reconcileTelemetryTicker()
    }

    func closeMoonlightPlayWindow(hostId: String) {
        guard driver.activeMoonlightContext?.hostId == hostId else { return }
        activePlaySession = .none
        driver.audioRoute.userLocalSoundMuted = false
        driver.reconfigurator.resetLiveState(for: nil)
        driver.setActiveDiagnostic(nil)
        driver.closePlayWindowUI()
    }

    func stopDeltaForForget(connectionId id: String) -> ScreenWriteDelta? {
        let state = snapshots[id]?.state
        if activeMediaConnectionId == id {
            driver.mediaHost.stopMediaSession(closeSocket: false)
            if case .satellite(id) = activePlaySession {
                activePlaySession = .none
            }
            driver.closePlaySurface(for: id)
            driver.updatePlayWindowAndMenuBar()
        }
        guard let state else { return nil }
        let clearVideo = switch state.video {
        case .selfDevice, .cast(_, _, .selfDevice): true
        case .none, .other, .cast(_, _, .other): false
        }
        let clearAudio = state.audio.on == .selfDevice && state.audio.route == .device
        guard clearVideo || clearAudio else { return nil }
        return ScreenWriteDelta(video: clearVideo ? "none" : nil, audio: clearAudio ? "none" : nil)
    }

    func handleSystemSleep() {
        if case let .moonlight(context) = activePlaySession {
            activePlaySession = .none
            driver.audioRoute.userLocalSoundMuted = false
            driver.reconfigurator.liveSessionQuickSettings = nil
            driver.setActiveDiagnostic(nil)
            hostBridge.stopMoonlightStream(hostId: context.hostId)
            driver.closePlayWindowUI()
        }
        driver.mediaHost.stopMediaSession(closeSocket: false)
        driver.audioRoute.userLocalSoundMuted = false
        if case .satellite = activePlaySession {
            activePlaySession = .none
            driver.setActiveDiagnostic(nil)
            driver.closePlayWindowUI()
        }
        driver.mediaHost.displayWake.release()
        driver.updatePlayWindowAndMenuBar()
    }

    func setPlayWindowVisibility(visible: Bool, miniaturized: Bool) {
        driver.mediaHost.displayWake.setWindowState(visible: visible, miniaturized: miniaturized)
    }

    func setPlayWindowDisplayWakeActive(_ active: Bool) {
        driver.mediaHost.displayWake.setWindowState(visible: active, miniaturized: false)
    }

    func setAppActive(_ active: Bool) {
        driver.audioRoute.setAppActive(active) { [weak self] toast in
            self?.hostBridge.handleScreenEvent(.soundEndedToast(toast))
        }
        driver.syncPublishedOutputs()
    }

    func cancelPendingTilePress() {
        guard let pending = driver.state.pendingTilePress else { return }
        driver.state.pendingTilePress = nil
        driver.updatePendingTileState(connectionId: pending.connectionId, appId: nil)
    }

    func flushStopForQuit() async {
        await driver.writeHandler.deliverQuitStops(driver.writeHandler.captureAndClearQuitState())
    }

    func stopAllForQuit() {
        let quitState = driver.writeHandler.captureAndClearQuitState()
        guard !quitState.v8Streams.isEmpty || quitState.pendingDelta != nil else { return }
        Task { @MainActor [weak self] in await self?.driver.writeHandler.deliverQuitStops(quitState) }
    }

    func stopActivePlaySessionIfNeeded(exceptConnectionId newId: String?) async {
        await driver.mediaOrchestrator.stopActivePlaySessionIfNeeded(exceptConnectionId: newId)
    }

    private func prepareMultiStreamCreate(
        connectionId id: String,
        appId: String?
    ) async -> (StreamQuickSettings, ScreenDisplayMetrics) {
        driver.multiStream.activeJoinPrompt = nil
        driver.multiStream.conflictNotice = nil
        driver.syncPublishedOutputs()
        await driver.mediaOrchestrator.stopActivePlaySessionIfNeeded(exceptConnectionId: id)
        return (resolvedStreamSettings(connectionId: id, appId: appId), hostBridge.displayMetrics())
    }

    private func applyMoonlightLiveQuickSettings(
        hostId id: String,
        settings: StreamQuickSettings,
        path: StreamLiveReconfigurePath
    ) async {
        if case var .moonlight(ctx) = activePlaySession, ctx.hostId == id {
            ctx.quickSettings = settings
            activePlaySession = .moonlight(ctx)
        }
        await driver.reconfigurator.reconfigureMoonlight(
            hostId: id,
            settings: settings,
            path: path,
            onStateChanged: { [weak self] in
                guard let self else { return }
                mutatePlayWindow {
                    $0.liveReconfigureState = driver.reconfigurator.liveReconfigureState
                    $0.liveReconfigureHelperNote = driver.reconfigurator.liveReconfigureHelperNote
                }
            },
            reconfigure: { [weak self] hid, next in
                await self?.hostBridge.reconfigureMoonlightStream(hostId: hid, settings: next) ?? false
            }
        )
    }
}
