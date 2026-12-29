// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import Foundation

/// Exhaustive `ScreenEffectExecuting` bridge, connection-pool callback wiring,
/// and Play Window projection helpers on `ScreenSessionDriver`.
extension ScreenSessionDriver: ScreenEffectExecuting {

    func openMediaLane(offer: ScreenStreamOffer, for pcId: String) async {
        await mediaOrchestrator.openDirectMediaSession(offer: offer, for: pcId)
    }

    func openPlaySurface(for pcId: String) {
        guard mediaHost.activeMediaConnectionId == pcId, mediaHost.activeSession?.hasVideo == true else {
            return
        }
        if case let .moonlight(moon) = state.activePlaySession {
            hostBridge.stopMoonlightStream(hostId: moon.hostId)
        }
        state.activePlaySession = .satellite(connectionId: pcId)
        resetDiagnosticsForNewStream()
        if sink?.playWindow.isOpen != true {
            sink?.mutatePlayWindow {
                $0.isOpen = true
                $0.connectionId = pcId
            }
            if sink?.snapshots[pcId]?.state?.audio.route == .off, let sink {
                var snaps = sink.snapshots
                closeAndWatch.armSoundOffBanner(for: pcId, snapshots: &snaps)
                sink.snapshots = snaps
            }
            hostBridge.handleScreenEvent(.openPlayWindow)
        }
    }

    func closePlaySurface(for pcId: String) {
        if sink?.playWindow.isOpen == true, sink?.playWindow.connectionId == pcId {
            closePlayWindowUI()
        }
    }

    /// macOS auto-binds controllers upfront in `PlaySessionCoordinator` before calling `ScreenCoordinator`.
    func autoBindControllers(for _: String) {}

    func teardownMediaLane(for pcId: String) {
        mediaOrchestrator.tearDownActiveMediaForConnection(pcId)
    }

    func deleteV8Stream(streamId: UInt32, stopApp: Bool, for pcId: String) async {
        _ = await restGateway.deleteScreenStream(for: pcId, streamId: streamId, stopApp: stopApp)
    }

    func patchV8StreamToSoundAlone(streamId: UInt32, for pcId: String) async {
        let reply = await restGateway.patchScreenStream(
            for: pcId,
            streamId: streamId,
            request: PatchStreamRequest(displaySource: .none(), audio: CreateStreamAudioRequest(route: .deviceOnly))
        )
        multiStream.markSoundAlone(details: reply?.stream, for: pcId)
        if case .satellite(pcId) = state.activePlaySession {
            state.activePlaySession = .none
        }
    }

    func postLegacyStopVideo(keepSoundAlone: Bool, for pcId: String) async {
        let delta = ScreenDecisions.writeDelta(
            for: .stopPicture(alsoStopSoundHere: !keepSoundAlone),
            currentState: sink?.snapshots[pcId]?.state,
            viewer: nil,
            keepStreamId: nil
        )
        await sendWrite(connectionId: pcId, delta: delta, openPlayWindowOnSelfVideo: false)
    }

    func stopMoonlightStream(for pcId: String) {
        hostBridge.stopMoonlightStream(hostId: pcId)
    }

    func revokeScreenGrant(for pcId: String) {
        grants.markScreenRevoked(for: pcId)
        refreshRememberedGrants()
        if let conn = wifi.connections[pcId] {
            syncAccess(for: pcId, conn: conn)
        }
    }

    func surfaceConflict(_ notice: MultiStreamConflictNotice, for _: String) {
        multiStream.conflictNotice = notice
        syncPublishedOutputs()
        updatePlayWindowAndMenuBar()
    }

    func surfaceAdminStopped(for pcId: String) {
        state.activePlaySession = .none
        recordLocalEnding(.stoppedByAdmin, for: pcId)
    }
}

extension ScreenSessionDriver {

    func makeConnectionCallbacks() -> ScreenConnectionBridge.Callbacks {
        ScreenConnectionBridge.Callbacks(
            onRefreshNeeded: { [weak self] id in await self?.refresh(connectionId: id) },
            onEnteredLiveGranted: { [weak self] id in await self?.handleEnteredLiveGranted(connectionId: id) },
            onLeftLiveSession: { [weak self] id in self?.handleLeftLiveSession(connectionId: id) },
            onGrantRevoked: { [weak self] id in self?.handleGrantRevoked(connectionId: id) },
            onLinkIdleOrStale: { [weak self] id in self?.clearPendingTilePress(for: id) },
            onSessionModeChanged: { [weak self] id, packet in self?.handleSessionModeNotice(id: id, packet: packet) },
            onClipboardText: { [weak self] id, text in
                self?.hostBridge.handleScreenEvent(.remoteClipboardReceived(connectionId: id, text: text))
            },
            onSyncAccess: { [weak self] id, conn in self?.syncAccess(for: id, conn: conn) },
            onConnectionRemoved: { [weak self] staleId in self?.handleConnectionRemoved(staleId) },
            onRefreshRememberedGrants: { [weak self] in self?.refreshRememberedGrants() }
        )
    }

    func syncCongestionEdge(_ telemetry: ScreenMediaTelemetry, now: Date) {
        evaluateLiveDiagnostics(telemetry: telemetry, now: now)
        let threshold = ScreenLiveDiagnosticsEvaluator.congestionTriggerLossPercent
        let wasCongested = (sink?.playWindow.telemetry.lossPercent ?? 0) > threshold
        if wasCongested != (sink?.activeDiagnostic == .congestion) {
            sink?.mutatePlayWindow { $0.telemetry = telemetry }
        }
    }

    func currentTelemetrySnapshot(activeSnap: PcScreenSnapshot?, activeState: ScreenStateResponse?) -> ScreenMediaTelemetry {
        let audioState = audioRoute.resolveTelemetryAudioState(
            hostSoundSupported: activeSnap?.access.hostSoundSupported ?? true,
            audio: activeState?.audio
        )
        return mediaHost.activeSession?.telemetrySnapshot(audioState: audioState)
            ?? ScreenMediaTelemetry(audioState: audioState)
    }

    func projectActivePlayWindow(
        activeId: String?,
        activeSnap: PcScreenSnapshot?,
        activeState: ScreenStateResponse?,
        pcName: String,
        holdingSatelliteVideo: Bool
    ) {
        guard let sink else { return }
        switch state.activePlaySession {
        case let .moonlight(context):
            let next = ScreenPlayWindowProjector.projectMoonlight(MoonlightPlayWindowInputs(
                currentWindow: sink.playWindow,
                context: context,
                quickSettings: reconfigurator.liveSessionQuickSettings ?? context.quickSettings,
                liveReconfigureState: reconfigurator.liveReconfigureState,
                liveReconfigureHelperNote: reconfigurator.liveReconfigureHelperNote,
                hostCapabilities: hostBridge.hostCapabilityGate(for: context.hostId),
                displayMetrics: hostBridge.displayMetrics(),
                clipboardSyncEnabled: grants.clipboardSyncEnabled(for: context.hostId),
                swapCommandControl: grants.swapCommandControl(for: context.hostId),
                userLocalSoundMuted: audioRoute.userLocalSoundMuted,
                outputInfo: audioRoute.currentOutputDeviceInfo(),
                hasSavedAudioOverride: reconfigurator.hasPersistedAudioOverride(
                    connectionId: context.hostId, appId: context.isDesktop ? nil : context.appId
                ),
                activeDiagnostic: sink.activeDiagnostic
            ))
            sink.applyProjectedPlayWindow(next)
        case let .satellite(satId):
            projectSatellitePlayWindow(
                satId: satId, activeId: activeId, fallbackName: pcName, holdingSatelliteVideo: holdingSatelliteVideo
            )
        case .none:
            let telemetry = currentTelemetrySnapshot(activeSnap: activeSnap, activeState: activeState)
            sink.publishTelemetry(summary: telemetry, perStage: nil)
            sink.applyProjectedPlayWindow(PlayWindowFacts(isOpen: false, displayMetrics: hostBridge.displayMetrics()))
        }
    }
}

private extension ScreenSessionDriver {

    func syncAccess(for id: String, conn: WifiConnection) {
        guard let sink else { return }
        var snap = sink.snapshots[id] ?? PcScreenSnapshot(connectionId: id)
        snap.access = conn.screenAccess
        sink.snapshots[id] = snap
        if conn.screenAccess.screenGranted {
            sink.sessionVisiblePlayIds.insert(id)
        }
    }

    func handleEnteredLiveGranted(connectionId id: String) async {
        await refresh(connectionId: id)
        if let pending = state.pendingTilePress, pending.connectionId == id {
            state.pendingTilePress = nil
            updatePendingTileState(connectionId: id, appId: nil)
            await playApp(connectionId: id, appId: pending.appId)
        }
    }

    func handleLeftLiveSession(connectionId id: String) {
        let wasVideo = mediaHost.activeMediaConnectionId == id
            && mediaHost.activeSession?.hasVideo == true
            && sink?.snapshots[id]?.state?.video == .selfDevice
        let wasSoundAlone = mediaHost.activeMediaConnectionId == id
            && !wasVideo
            && sink?.snapshots[id]?.state?.audio.on == .selfDevice
        mediaOrchestrator.tearDownActiveMediaForConnection(id)
        if wasVideo {
            recordLocalEnding(.connectionLost, for: id)
        } else if wasSoundAlone {
            audioRoute.deliverSoundEndedToast(.soundConnectionLost) { [weak self] msg in
                self?.hostBridge.handleScreenEvent(.soundEndedToast(msg))
            }
        }
        clearPendingTilePress(for: id)
        updatePlayWindowAndMenuBar()
    }

    func handleGrantRevoked(connectionId id: String) {
        mediaOrchestrator.tearDownActiveMediaForConnection(id)
        clearPendingTilePress(for: id)
        updatePlayWindowAndMenuBar()
    }

    func clearPendingTilePress(for id: String) {
        if let pending = state.pendingTilePress, pending.connectionId == id {
            state.pendingTilePress = nil
            updatePendingTileState(connectionId: id, appId: nil)
        }
    }

    func handleSessionModeNotice(id: String, packet: SessionModePacket) {
        if packet.reason != .userOverride {
            reconfigurator.sessionModeOverrides.removeValue(forKey: id)
        }
        if sink?.playWindow.isOpen == true,
           sink?.playWindow.connectionId == id,
           sink?.playWindow.sessionMode != packet.mode
        {
            sink?.mutatePlayWindow { $0.sessionMode = packet.mode }
            hostBridge.handleScreenEvent(.playSessionModeChanged)
        }
    }

    func handleConnectionRemoved(_ staleId: String) {
        sink?.snapshots.removeValue(forKey: staleId)
        if mediaHost.activeMediaConnectionId == staleId {
            mediaHost.stopMediaSession(closeSocket: false)
            closePlaySurface(for: staleId)
            updatePlayWindowAndMenuBar()
        }
        if audioRoute.pausedSoundConnectionId == staleId {
            audioRoute.pausedSoundConnectionId = nil
            updatePlayWindowAndMenuBar()
        }
    }

    func projectSatellitePlayWindow(
        satId: String,
        activeId: String?,
        fallbackName: String,
        holdingSatelliteVideo: Bool
    ) {
        guard let sink else { return }
        let satSnap = sink.snapshots[satId]
        let satState = satSnap?.state
        let telemetry = currentTelemetrySnapshot(activeSnap: satSnap, activeState: satState)
        sink.publishTelemetry(summary: telemetry, perStage: nil)
        let keepForDecoder = if case .decoderFallbackFailed = sink.activeDiagnostic {
            true
        } else {
            false
        }
        let holdingHere = (satId == activeId && holdingSatelliteVideo) || keepForDecoder
        if !holdingHere {
            state.activePlaySession = .none
        }
        let inputs = makeSatelliteProjectionInputs(
            satId: satId,
            satSnap: satSnap,
            satState: satState,
            fallbackName: fallbackName,
            telemetry: telemetry,
            holdingHere: holdingHere,
            sink: sink
        )
        sink.applyProjectedPlayWindow(ScreenPlayWindowProjector.projectSatellite(inputs))
    }

    func makeSatelliteProjectionInputs(
        satId: String,
        satSnap: PcScreenSnapshot?,
        satState: ScreenStateResponse?,
        fallbackName: String,
        telemetry: ScreenMediaTelemetry,
        holdingHere: Bool,
        sink: any ScreenCoordinatorStateSink
    ) -> SatellitePlayWindowInputs {
        let satConn = wifi.connections[satId]
        let satName = satConn.map { $0.server.name.isEmpty ? $0.server.ip : $0.server.name } ?? fallbackName
        let v8Stream = multiStream.activeV8Streams[satId]
        let audioFacts = audioRoute.buildSatelliteAudioStreamFacts(
            activeSnap: satSnap,
            activeState: satState,
            v8Stream: v8Stream,
            telemetry: telemetry,
            hasSavedAudioOverride: reconfigurator.hasPersistedAudioOverride(connectionId: satId, appId: satState?.app?.id)
        )
        let resolvedQuick = reconfigurator.liveSessionQuickSettings
            ?? reconfigurator.resolvedStreamSettings(
                connectionId: satId, appId: satState?.app?.id, global: hostBridge.globalStreamSettings()
            )
        return SatellitePlayWindowInputs(
            activeId: satId,
            isCurrentlyOpen: sink.playWindow.isOpen,
            holdingVideoHere: holdingHere,
            activeSnap: satSnap,
            activeState: satState,
            isLinkFaltering: satConn?.state == .faltering,
            pcName: satName,
            telemetry: telemetry,
            v8Stream: v8Stream,
            sessionModeOverride: reconfigurator.sessionModeOverrides[satId],
            quickSettings: resolvedQuick,
            liveReconfigureState: reconfigurator.liveReconfigureState,
            liveReconfigureHelperNote: reconfigurator.liveReconfigureHelperNote,
            hostCapabilities: hostBridge.hostCapabilityGate(for: satId),
            displayMetrics: hostBridge.displayMetrics(),
            clipboardSyncEnabled: grants.clipboardSyncEnabled(for: satId),
            swapCommandControl: grants.swapCommandControl(for: satId),
            audioStream: audioFacts,
            activeDiagnostic: sink.activeDiagnostic,
            multiStreamInfoBanner: multiStream.infoBanner,
            multiStreamConflict: multiStream.conflictNotice
        )
    }
}
