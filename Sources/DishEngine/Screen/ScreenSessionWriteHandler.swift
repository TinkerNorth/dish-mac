// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore

/// Captured active stream stops drained during macOS app quit (`MAC-B3`).
struct ScreenQuitSnapshot {
    let v8Streams: [String: ActiveV8StreamState]
    let pendingDelta: (connectionId: String, delta: ScreenWriteDelta)?
}

/// Owns REST write convergence, Protocol 8 stream creation/patching, close-app tracking,
/// audio write commands, Play-app launch, and quit teardown for `ScreenSessionDriver`.
@MainActor
final class ScreenSessionWriteHandler {

    weak var driver: ScreenSessionDriver?

    func sendWrite(connectionId id: String, delta: ScreenWriteDelta, openPlayWindowOnSelfVideo: Bool) async {
        guard let driver else { return }
        driver.connectionBridge.beginWrite(for: id)
        defer { driver.connectionBridge.endWrite(for: id) }
        guard let reply = await driver.restGateway.writeScreenDelta(for: id, delta: delta) else {
            driver.recordLocalEnding(.connectionLost, for: id)
            return
        }
        if reply.httpStatus == 200, let state = reply.state {
            await handleWriteSuccess(
                state: state,
                for: id,
                delta: delta,
                openPlayWindowOnSelfVideo: openPlayWindowOnSelfVideo
            )
            return
        }
        await handleWriteError(reply, for: id, delta: delta)
    }

    func recordAppliedSnapshot(state: ScreenStateResponse, for id: String) {
        guard let driver, let sink = driver.sink else { return }
        var snap = sink.snapshots[id] ?? PcScreenSnapshot(connectionId: id)
        snap.state = state
        if let conn = driver.wifi.connections[id] {
            snap.access = conn.screenAccess
        }
        driver.closeAndWatch.reconcileSoundOffBanner(state: state, for: id, into: &snap)
        driver.closeAndWatch.reconcileClosingTracker(state: state, for: id, into: &snap)
        if state.video == .selfDevice || state.audio.on == .selfDevice {
            snap.localEnding = nil
            driver.closeAndWatch.clearLocalEndingTimer(for: id)
        }
        sink.snapshots[id] = snap
        driver.grants.rememberScreenApps(state.apps, for: id)
        driver.refreshRememberedGrants()
    }

    func setSoundHere(connectionId id: String) async {
        guard let driver else { return }
        if driver.mediaHost.activeMediaConnectionId != nil, driver.mediaHost.activeMediaConnectionId != id {
            await driver.mediaOrchestrator.stopOtherPcAudioIfNeeded(startingOn: id)
        }
        driver.audioRoute.pausedSoundConnectionId = nil
        driver.audioRoute.userLocalSoundMuted = false
        driver.mediaHost.setLocalAudioMuted(false)
        let delta = ScreenDecisions.writeDelta(
            for: .soundHereOn,
            currentState: driver.sink?.snapshots[id]?.state,
            viewer: driver.mediaHost.viewerDescriptor(metrics: driver.hostBridge.displayMetrics()),
            keepStreamId: driver.activeStreamId(for: id)
        )
        await sendWrite(connectionId: id, delta: delta, openPlayWindowOnSelfVideo: false)
    }

    func setSoundOff(connectionId id: String, keepNowPlayingPaused: Bool) async {
        guard let driver else { return }
        driver.audioRoute.pausedSoundConnectionId = keepNowPlayingPaused
            ? id
            : (driver.audioRoute.pausedSoundConnectionId == id ? nil : driver.audioRoute.pausedSoundConnectionId)
        let delta = ScreenDecisions.writeDelta(
            for: .soundOff,
            currentState: driver.sink?.snapshots[id]?.state,
            viewer: nil,
            keepStreamId: nil
        )
        await sendWrite(connectionId: id, delta: delta, openPlayWindowOnSelfVideo: false)
    }

    func setSoundWithScreen(connectionId id: String) async {
        guard let driver else { return }
        driver.audioRoute.pausedSoundConnectionId = nil
        driver.audioRoute.userLocalSoundMuted = false
        driver.mediaHost.setLocalAudioMuted(false)
        let delta = ScreenDecisions.writeDelta(
            for: .soundWithScreen, currentState: driver.sink?.snapshots[id]?.state, viewer: nil, keepStreamId: nil
        )
        await sendWrite(connectionId: id, delta: delta, openPlayWindowOnSelfVideo: false)
    }

    func showHere(connectionId id: String) async {
        guard let driver else { return }
        driver.clearLocalEnding(for: id)
        await driver.mediaOrchestrator.stopActivePlaySessionIfNeeded(exceptConnectionId: id)
        let current = driver.sink?.snapshots[id]?.state
        let resolved = driver.reconfigurator.resolvedStreamSettings(
            connectionId: id,
            appId: current?.app?.id ?? "desktop",
            global: driver.hostBridge.globalStreamSettings()
        )
        driver.reconfigurator.resetLiveState(for: resolved)
        driver.mediaHost.frameMailbox.pacingMode = resolved.pacingMode
        let metrics = driver.hostBridge.displayMetrics()
        driver.reconfigurator.applyResolvedSessionModeOverride(resolved.sessionMode, for: id)
        let delta = ScreenDecisions.writeDelta(
            for: .showHere,
            currentState: current,
            viewer: driver.mediaHost.viewerDescriptor(metrics: metrics),
            keepStreamId: driver.activeStreamId(for: id),
            quickSettings: resolved.wirePayload(displayWidth: metrics.width, displayHeight: metrics.height),
            sessionMode: resolved.sessionMode.rawValue
        )
        await sendWrite(connectionId: id, delta: delta, openPlayWindowOnSelfVideo: true)
    }

    func playApp(connectionId id: String, appId: String) async {
        guard let driver else { return }
        driver.clearLocalEnding(for: id)
        if let conn = driver.wifi.connections[id], conn.state != .live {
            driver.state.pendingTilePress = (id, appId)
            driver.updatePendingTileState(connectionId: id, appId: appId)
            driver.wifi.connect(to: conn.server, intent: .userInitiated)
            return
        }
        let current = driver.sink?.snapshots[id]?.state
        let willShowHere = (current?.video ?? ScreenVideoPlace.none) == ScreenVideoPlace.none
        if willShowHere {
            await driver.mediaOrchestrator.stopActivePlaySessionIfNeeded(exceptConnectionId: id)
        }
        let resolved = driver.reconfigurator.resolvedStreamSettings(
            connectionId: id,
            appId: appId,
            global: driver.hostBridge.globalStreamSettings()
        )
        driver.reconfigurator.resetLiveState(for: resolved)
        driver.mediaHost.frameMailbox.pacingMode = resolved.pacingMode
        let metrics = driver.hostBridge.displayMetrics()
        driver.reconfigurator.applyResolvedSessionModeOverride(resolved.sessionMode, for: id)
        let delta = ScreenDecisions.writeDelta(
            for: .playApp(appId: appId),
            currentState: current,
            viewer: willShowHere ? driver.mediaHost.viewerDescriptor(metrics: metrics) : nil,
            keepStreamId: willShowHere ? driver.activeStreamId(for: id) : nil,
            quickSettings: resolved.wirePayload(displayWidth: metrics.width, displayHeight: metrics.height),
            sessionMode: resolved.sessionMode.rawValue
        )
        await sendWrite(connectionId: id, delta: delta, openPlayWindowOnSelfVideo: true)
    }

    func performCloseApp(connectionId id: String, appId: String, appName: String, force: Bool) async {
        guard let driver, let sink = driver.sink else { return }
        var snaps = sink.snapshots
        driver.closeAndWatch.beginCloseApp(connectionId: id, appId: appId, appName: appName, snapshots: &snaps)
        sink.snapshots = snaps
        driver.updatePlayWindowAndMenuBar()
        guard let reply = await driver.restGateway.closeScreenApp(for: id, appId: appId, force: force) else {
            var rollback = sink.snapshots
            driver.closeAndWatch.cancelCloseTracker(connectionId: id, snapshots: &rollback)
            sink.snapshots = rollback
            driver.updatePlayWindowAndMenuBar()
            return
        }
        driver.closeAndWatch.markCloseDeleteCompleted(connectionId: id, appId: appId)
        if let state = reply.state {
            await driver.applyState(state, for: id)
            return
        }
        var clearSnaps = sink.snapshots
        driver.closeAndWatch.cancelCloseTracker(connectionId: id, snapshots: &clearSnaps)
        sink.snapshots = clearSnaps
        _ = await driver.handleScreenNotGrantedIfNeeded(
            operation: .fetchState,
            httpStatus: reply.httpStatus,
            code: reply.code,
            error: reply.error,
            for: id
        )
        driver.updatePlayWindowAndMenuBar()
    }

    func sendCreateStream(connectionId id: String, request: CreateStreamRequest, resolved: StreamQuickSettings) async {
        guard let driver else { return }
        driver.reconfigurator.resetLiveState(for: resolved)
        driver.multiStream.infoBanner = nil
        driver.mediaHost.frameMailbox.pacingMode = resolved.pacingMode
        guard let reply = await driver.restGateway.createScreenStream(for: id, request: request) else {
            driver.recordLocalEnding(.connectionLost, for: id)
            return
        }
        let route = request.audio?.route ?? .withStream
        let succeeded = await driver.multiStream.handleCreateReply(reply, for: id, route: route, executor: driver)
        if succeeded {
            await driver.refresh(connectionId: id)
            driver.updatePlayWindowAndMenuBar()
            return
        }
        let isDenied = reply.forbidden
            && ScreenMultiStreamCoordinator.isScreenNotGrantedError(code: reply.code, error: reply.error)
        if driver.multiStream.conflictNotice == nil, !isDenied {
            driver.recordLocalEnding(reply.reachable ? .couldntShowScreen : .connectionLost, for: id)
            driver.updatePlayWindowAndMenuBar()
        }
    }

    func applySatelliteLiveSettings(
        connectionId id: String,
        settings: StreamQuickSettings,
        path: StreamLiveReconfigurePath,
        changedChroma: ScreenChromaSubsampling?
    ) async {
        guard let driver else { return }
        driver.reconfigurator.liveReconfigureState = driver.reconfigurator.reconfigureState(for: path)
        driver.sink?.mutatePlayWindow { $0.liveReconfigureState = driver.reconfigurator.liveReconfigureState }
        let metrics = driver.hostBridge.displayMetrics()
        let wire = settings.wirePayload(displayWidth: metrics.width, displayHeight: metrics.height)
        let modeWire = settings.sessionMode.rawValue
        let keepId = driver.activeStreamId(for: id)
        if let patchReply = await driver.reconfigurator.tryPatchMultiStreamQuickSettings(
            connectionId: id,
            isMultiStreamEnabled: driver.sink?.snapshots[id]?.state?.multiStream?.enabled == true,
            streamId: keepId,
            sessionMode: modeWire,
            wire: wire
        ) {
            await applyPatchMultiStreamReply(patchReply, connectionId: id, changedChroma: changedChroma)
            driver.reconfigurator.liveReconfigureState = .idle
            await driver.refresh(connectionId: id)
            driver.updatePlayWindowAndMenuBar()
            return
        }
        await applyLegacyLiveSettings(connectionId: id, keepId: keepId, modeWire: modeWire, wire: wire, metrics: metrics)
    }

    func captureAndClearQuitState() -> ScreenQuitSnapshot {
        guard let driver else { return ScreenQuitSnapshot(v8Streams: [:], pendingDelta: nil) }
        if case let .moonlight(context) = driver.state.activePlaySession {
            driver.state.activePlaySession = .none
            driver.audioRoute.userLocalSoundMuted = false
            driver.hostBridge.stopMoonlightStream(hostId: context.hostId)
        }
        let v8Streams = driver.multiStream.takeAllStreamsForQuit()
        let pending = quitStopDelta()
        if case .satellite = driver.state.activePlaySession {
            driver.state.activePlaySession = .none
        }
        driver.mediaHost.stopMediaSession(closeSocket: true)
        driver.mediaHost.displayWake.release()
        driver.audioRoute.resetForStop()
        driver.syncPublishedOutputs()
        return ScreenQuitSnapshot(v8Streams: v8Streams, pendingDelta: pending)
    }

    func deliverQuitStops(_ snapshot: ScreenQuitSnapshot) async {
        guard let driver else { return }
        for (cid, stream) in snapshot.v8Streams {
            _ = await driver.restGateway.deleteScreenStream(for: cid, streamId: stream.streamId, stopApp: false)
        }
        if let pending = snapshot.pendingDelta, snapshot.v8Streams[pending.connectionId] == nil {
            _ = await driver.restGateway.writeScreenDelta(for: pending.connectionId, delta: pending.delta)
        }
    }

    func quitStopDelta() -> (connectionId: String, delta: ScreenWriteDelta)? {
        guard let driver,
              let activeId = driver.mediaHost.activeMediaConnectionId,
              let activeState = driver.sink?.snapshots[activeId]?.state else
        {
            return nil
        }
        let clearVideo = activeState.video == .selfDevice
        let clearAudio = activeState.audio.on == .selfDevice && activeState.audio.route == .device
        guard clearVideo || clearAudio else { return nil }
        return (activeId, ScreenWriteDelta(video: clearVideo ? "none" : nil, audio: clearAudio ? "none" : nil))
    }

    func applyTargetsResponse(_ body: ScreenTargetsResponse, for id: String) {
        guard let sink = driver?.sink else { return }
        var snap = sink.snapshots[id] ?? PcScreenSnapshot(connectionId: id)
        snap.targets = body.targets
        snap.targetsSearching = body.searching
        snap.castBlocked = body.castBlocked
        sink.snapshots[id] = snap
    }
}

private extension ScreenSessionWriteHandler {

    func applyLegacyLiveSettings(
        connectionId id: String,
        keepId: UInt32?,
        modeWire: String,
        wire: StreamQuickSettingsWire,
        metrics: ScreenDisplayMetrics
    ) async {
        guard let driver else { return }
        let reply = await driver.reconfigurator.sendLegacyLiveQuickSettings(
            connectionId: id,
            keepId: keepId,
            sessionMode: modeWire,
            wire: wire
        )
        if let reply, reply.httpStatus == 200, let state = reply.state {
            driver.reconfigurator.liveReconfigureState = .idle
            await driver.applyState(state, for: id)
            return
        }
        if reply?.httpStatus == 400 || driver.mediaHost.activeSession == nil {
            let fallback = ScreenWriteDelta(
                video: "self",
                keep: keepId,
                viewer: driver.mediaHost.viewerDescriptor(metrics: metrics),
                sessionMode: modeWire,
                quickSettings: wire
            )
            await sendWrite(connectionId: id, delta: fallback, openPlayWindowOnSelfVideo: true)
        }
        driver.reconfigurator.liveReconfigureState = .idle
        driver.updatePlayWindowAndMenuBar()
    }

    func handleWriteSuccess(
        state: ScreenStateResponse,
        for id: String,
        delta: ScreenWriteDelta,
        openPlayWindowOnSelfVideo: Bool
    ) async {
        guard let driver else { return }
        let soundSupported = driver.sink?.snapshots[id]?.access.hostSoundSupported ?? true
        let requestedSound = delta.audio == "self" || delta.audio == "picture"
        let silentSound = soundSupported && requestedSound && state.app != nil && state.audio.on == .none
        await driver.applyState(state, for: id)
        if let sink = driver.sink {
            var snaps = sink.snapshots
            driver.closeAndWatch.updateCouldntPlaySound(for: id, failed: silentSound, snapshots: &snaps)
            sink.snapshots = snaps
        }
        if silentSound, state.video != .selfDevice {
            driver.audioRoute.deliverSoundEndedToast(.couldntPlaySound) { [weak driver] msg in
                driver?.hostBridge.handleScreenEvent(.soundEndedToast(msg))
            }
        }
        if openPlayWindowOnSelfVideo,
           state.video == .selfDevice,
           ScreenDecisions.offerMatchesViewer(state.stream, viewerTagHex: driver.mediaHost.heldViewerTagHex)
        {
            driver.state.activePlaySession = .satellite(connectionId: id)
            driver.sink?.mutatePlayWindow {
                $0.isOpen = true
                $0.connectionId = id
            }
            driver.hostBridge.handleScreenEvent(.openPlayWindow)
        }
        driver.updatePlayWindowAndMenuBar()
    }

    func handleWriteError(_ reply: ScreenStateReply, for id: String, delta: ScreenWriteDelta) async {
        guard let driver else { return }
        switch (reply.httpStatus, reply.error) {
        case (404, "unknownApp"):
            driver.recordLocalEnding(.couldntStart, for: id)
        case (404, "unknownTarget"):
            handleUnknownCastTarget(targetId: delta.video, for: id)
        case (422, "nothingPlayable"):
            handleNothingPlayable(for: id, delta: delta)
        case (403, _):
            _ = await driver.handleScreenNotGrantedIfNeeded(
                operation: .fetchState,
                httpStatus: reply.httpStatus,
                code: reply.code,
                error: reply.error,
                for: id
            )
        default:
            if !reply.reachable {
                driver.recordLocalEnding(.connectionLost, for: id)
            }
        }
        driver.updatePlayWindowAndMenuBar()
    }

    func handleNothingPlayable(for id: String, delta: ScreenWriteDelta) {
        guard let driver else { return }
        if delta.audio == "self", delta.video == nil {
            if let sink = driver.sink {
                var snaps = sink.snapshots
                driver.closeAndWatch.updateCouldntPlaySound(for: id, failed: true, snapshots: &snaps)
                sink.snapshots = snaps
            }
            driver.audioRoute.deliverSoundEndedToast(.couldntPlaySound) { [weak driver] msg in
                driver?.hostBridge.handleScreenEvent(.soundEndedToast(msg))
            }
        } else {
            driver.recordLocalEnding(.couldntShowScreen, for: id)
        }
    }

    func handleUnknownCastTarget(targetId: String?, for id: String) {
        guard let driver, let sink = driver.sink, var snap = sink.snapshots[id] else { return }
        if let notice = driver.castController.evictUnknownCastTarget(targetId: targetId, connectionId: id, snapshot: &snap) {
            sink.snapshots[id] = snap
            driver.hostBridge.handleScreenEvent(.castTargetGone(notice))
            Task { @MainActor [weak self, weak driver] in
                await driver?.castController.refreshTargetsNow(for: id) { cid, body in
                    self?.applyTargetsResponse(body, for: cid)
                }
            }
        }
    }

    func applyPatchMultiStreamReply(
        _ reply: MultiStreamReply,
        connectionId id: String,
        changedChroma: ScreenChromaSubsampling?
    ) async {
        guard let driver else { return }
        let updated = driver.multiStream.updateStreamFromPatch(reply, for: id)
        if reply.fastPath == 3, let offer = reply.makeStreamOffer() {
            await driver.mediaOrchestrator.openDirectMediaSession(offer: offer, for: id)
            return
        }
        guard driver.mediaHost.activeMediaConnectionId == id, let session = driver.mediaHost.activeSession else { return }
        let route = updated?.audioRoute ?? .withStream
        let audioOn = route != .pcOnly && route != .off
        let channels = reply.audioChannels ?? updated?.audioChannels ?? ScreenMediaConstants.audioChannels
        if let entry = reply.stream {
            session.updateMultiStreamTracks(
                video: entry,
                requestedChroma: changedChroma,
                audioEnabled: audioOn,
                audioChannels: channels
            )
        } else if reply.audioChannels != nil {
            session.updateAudioTrack(enabled: audioOn, channels: channels)
        }
    }
}

extension ScreenSessionWriteHandler {

    func setAudioRouteV8(connectionId id: String, route: MultiStreamAudioRoute) async {
        guard let driver else { return }
        if let v8Id = driver.multiStream.activeV8Streams[id]?.streamId ?? driver.activeStreamId(for: id),
           driver.sink?.snapshots[id]?.state?.multiStream?.enabled == true
        {
            driver.audioRoute.userLocalSoundMuted = false
            driver.mediaHost.setLocalAudioMuted(false)
            let reply = await driver.restGateway.patchScreenStream(
                for: id, streamId: v8Id, request: PatchStreamRequest(audio: CreateStreamAudioRequest(route: route))
            )
            if reply?.ok == true {
                let updated = driver.multiStream.updateStreamFromPatch(reply, for: id, fallbackStreamId: v8Id, route: route)
                if driver.mediaHost.activeMediaConnectionId == id, let session = driver.mediaHost.activeSession {
                    let channels = reply?.audioChannels ?? updated?.audioChannels ?? ScreenMediaConstants.audioChannels
                    session.updateAudioTrack(enabled: route != .pcOnly && route != .off, channels: channels)
                }
                await driver.refresh(connectionId: id)
                driver.updatePlayWindowAndMenuBar()
                return
            }
        }
        switch route {
        case .withStream, .both:
            await setSoundWithScreen(connectionId: id)
        case .deviceOnly:
            await setSoundHere(connectionId: id)
        case .pcOnly, .off:
            await setSoundOff(connectionId: id, keepNowPlayingPaused: false)
        }
    }

    func switchActiveDisplay(connectionId id: String, displayId: String) async {
        guard let driver,
              let sid = driver.multiStream.activeV8Streams[id]?.streamId ?? driver.activeStreamId(for: id) else
        {
            return
        }
        let reply = await driver.restGateway.patchScreenStream(
            for: id, streamId: sid, request: PatchStreamRequest(displaySource: .attach(displayId: displayId))
        )
        if let updated = reply?.stream {
            driver.multiStream.updateDisplayId(displayId, details: updated, streamId: sid, for: id)
            driver.updatePlayWindowAndMenuBar()
        }
        if reply?.ok == true {
            await driver.refresh(connectionId: id)
        }
    }
}
