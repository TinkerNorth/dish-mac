// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.
//
// User acts, REST convergence, stream opening/teardown, single-PC viewer
// enforcement, Cast target polling, Play window & Now Playing updates.

import DishCore
import Foundation

package extension ScreenCoordinator {

    // MARK: - Public control acts

    /// Refresh `GET /api/screen` for one PC and reconcile media/UI state.
    internal func refresh(connectionId id: String) async {
        guard let reply = await restGateway.fetchScreenState(for: id) else { return }
        if handleScreenNotGrantedIfNeeded(
            operation: .fetchState,
            httpStatus: reply.httpStatus,
            code: reply.code,
            error: reply.error,
            for: id
        ) {
            return
        }
        guard let state = reply.state else { return }
        await applyState(state, for: id)
    }

    /// Unified 403 `SCREEN_NOT_GRANTED` handler routed through `ScreenSessionReducer`
    /// (MAC-B2 / ERR-WIRE-08): only explicit `SCREEN_NOT_GRANTED` revokes the grant.
    @discardableResult
    internal func handleScreenNotGrantedIfNeeded(
        operation: ScreenHttpOperation,
        httpStatus: Int,
        code: String?,
        error: String?,
        for id: String
    ) -> Bool {
        guard httpStatus == 403, isScreenNotGrantedError(code: code, error: error) else { return false }
        let payload = ScreenHttpErrorPayload(
            operation: operation,
            status: httpStatus,
            code: ProtocolConstants.screenNotGrantedCode,
            error: error ?? ""
        )
        let (_, effects) = reduceScreenSession(ScreenPcState(screenGranted: true), .httpError(payload))
        for effect in effects {
            switch effect {
            case .revokeScreenGrant:
                wifi.store.markScreenRevoked(for: id)
                refreshRememberedGrants()
                if let conn = wifi.connections[id] {
                    syncAccess(for: id, conn: conn)
                }
            case .teardownMediaLane:
                tearDownActiveMediaForConnection(id)
            case .closePlaySurface:
                if playWindow.isOpen, playWindow.connectionId == id {
                    closePlayWindowUI()
                }
            default:
                break
            }
        }
        return true
    }

    /// ERR-WIRE-08: `SCREEN_NOT_GRANTED` is the SOLE code that revokes the
    /// remembered screen grant; bare 403 or role-scoped `FORBIDDEN` never revokes it.
    internal func isScreenNotGrantedError(code: String?, error: String?) -> Bool {
        let token = (code ?? error ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !token.isEmpty else { return false }
        return token.caseInsensitiveCompare(ProtocolConstants.screenNotGrantedCode) == .orderedSame
            || token == "screenNotGranted"
    }

    /// Play an app tile on a PC (from Home Play card, PC Detail, or Library).
    func playApp(connectionId id: String, appId: String) async {
        clearLocalEnding(for: id)
        if let conn = wifi.connections[id], conn.state != .live {
            pendingTilePress = (id, appId)
            updatePendingTileState(connectionId: id, appId: appId)
            wifi.connect(to: conn.server, intent: .userInitiated)
            return
        }
        let current = snapshots[id]?.state
        let willShowHere = (current?.video ?? ScreenVideoPlace.none) == ScreenVideoPlace.none
        if willShowHere {
            await stopActivePlaySessionIfNeeded(exceptConnectionId: id)
        }
        let resolved = resolvedStreamSettings(connectionId: id, appId: appId)
        liveSessionQuickSettings = resolved
        liveReconfigureState = .idle
        liveReconfigureHelperNote = nil
        frameMailbox.pacingMode = resolved.pacingMode
        let metrics = displayMetricsProvider()
        let viewer = willShowHere ? viewerDescriptor() : nil
        let keepId = willShowHere ? activeStreamId(for: id) : nil
        applyResolvedSessionModeOverride(resolved.sessionMode, for: id)
        let explicitMode = resolved.sessionMode.rawValue
        let delta = ScreenDecisions.writeDelta(
            for: .playApp(appId: appId),
            currentState: current,
            viewer: viewer,
            keepStreamId: keepId,
            quickSettings: resolved.wirePayload(displayWidth: metrics.width, displayHeight: metrics.height),
            sessionMode: explicitMode
        )
        await sendWrite(connectionId: id, delta: delta, openPlayWindowOnSelfVideo: true)
    }

    /// Show the PC's screen here in the dedicated Play window.
    func showHere(connectionId id: String) async {
        clearLocalEnding(for: id)
        await stopActivePlaySessionIfNeeded(exceptConnectionId: id)
        let current = snapshots[id]?.state
        let activeAppId = current?.app?.id ?? "desktop"
        let resolved = resolvedStreamSettings(connectionId: id, appId: activeAppId)
        liveSessionQuickSettings = resolved
        liveReconfigureState = .idle
        liveReconfigureHelperNote = nil
        frameMailbox.pacingMode = resolved.pacingMode
        let metrics = displayMetricsProvider()
        applyResolvedSessionModeOverride(resolved.sessionMode, for: id)
        let explicitMode = resolved.sessionMode.rawValue
        let delta = ScreenDecisions.writeDelta(
            for: .showHere,
            currentState: current,
            viewer: viewerDescriptor(),
            keepStreamId: activeStreamId(for: id),
            quickSettings: resolved.wirePayload(displayWidth: metrics.width, displayHeight: metrics.height),
            sessionMode: explicitMode
        )
        await sendWrite(connectionId: id, delta: delta, openPlayWindowOnSelfVideo: true)
    }

    /// Launch `appId` directly onto a Cast target (`cast:<id>`) in a single write
    /// without flashing the local Mac Play window open (M-3).
    func playAppOnCast(connectionId id: String, appId: String, targetId: String) async {
        clearLocalEnding(for: id)
        if let conn = wifi.connections[id], conn.state != .live {
            pendingTilePress = (id, appId)
            updatePendingTileState(connectionId: id, appId: appId)
            wifi.connect(to: conn.server, intent: .userInitiated)
            return
        }
        let delta = ScreenWriteDelta(app: appId, video: targetId)
        await sendWrite(connectionId: id, delta: delta, openPlayWindowOnSelfVideo: false)
    }

    /// Send the PC's picture to a Cast target (`cast:<id>`).
    func showOnCast(connectionId id: String, targetId: String) async {
        clearLocalEnding(for: id)
        let delta = ScreenDecisions.writeDelta(
            for: .showOnCast(targetId: targetId),
            currentState: snapshots[id]?.state,
            viewer: nil,
            keepStreamId: nil
        )
        await sendWrite(connectionId: id, delta: delta, openPlayWindowOnSelfVideo: false)
    }

    /// Stop the picture (and sound if held alone here when requested).
    func stopPicture(connectionId id: String, alsoStopSoundHere: Bool = false) async {
        let delta = ScreenDecisions.writeDelta(
            for: .stopPicture(alsoStopSoundHere: alsoStopSoundHere),
            currentState: snapshots[id]?.state,
            viewer: nil,
            keepStreamId: nil
        )
        await sendWrite(connectionId: id, delta: delta, openPlayWindowOnSelfVideo: false)
    }

    /// Move or bring PC sound onto this Mac.
    func setSoundHere(connectionId id: String) async {
        if activeMediaConnectionId != nil, activeMediaConnectionId != id {
            await stopOtherPcAudioIfNeeded(startingOn: id)
        }
        pausedSoundConnectionId = nil
        userLocalSoundMuted = false
        activeSession?.setLocalAudioMuted(false)
        let delta = ScreenDecisions.writeDelta(
            for: .soundHereOn,
            currentState: snapshots[id]?.state,
            viewer: viewerDescriptor(),
            keepStreamId: activeStreamId(for: id)
        )
        await sendWrite(connectionId: id, delta: delta, openPlayWindowOnSelfVideo: false)
    }

    /// Return PC sound to wherever the picture is (`audio: "picture"`).
    func setSoundWithScreen(connectionId id: String) async {
        pausedSoundConnectionId = nil
        userLocalSoundMuted = false
        activeSession?.setLocalAudioMuted(false)
        let delta = ScreenDecisions.writeDelta(
            for: .soundWithScreen,
            currentState: snapshots[id]?.state,
            viewer: nil,
            keepStreamId: nil
        )
        await sendWrite(connectionId: id, delta: delta, openPlayWindowOnSelfVideo: false)
    }

    /// Turn PC sound off (`audio: "none"`).
    func setSoundOff(connectionId id: String, keepNowPlayingPaused: Bool = false) async {
        if keepNowPlayingPaused {
            pausedSoundConnectionId = id
        } else if pausedSoundConnectionId == id {
            pausedSoundConnectionId = nil
        }
        let delta = ScreenDecisions.writeDelta(
            for: .soundOff,
            currentState: snapshots[id]?.state,
            viewer: nil,
            keepStreamId: nil
        )
        await sendWrite(connectionId: id, delta: delta, openPlayWindowOnSelfVideo: false)
    }

    // MARK: - Internal convergence

    internal func sendWrite(connectionId id: String, delta: ScreenWriteDelta, openPlayWindowOnSelfVideo: Bool) async {
        writeInFlightCount[id, default: 0] += 1
        defer {
            let remaining = (writeInFlightCount[id] ?? 1) - 1
            writeInFlightCount[id] = remaining > 0 ? remaining : nil
        }
        guard let reply = await restGateway.writeScreenDelta(for: id, delta: delta) else {
            recordLocalEnding(.connectionLost, for: id)
            return
        }
        if reply.httpStatus == 200, let state = reply.state {
            await handleWriteSuccess(state: state, for: id, delta: delta, openPlayWindowOnSelfVideo: openPlayWindowOnSelfVideo)
            return
        }
        handleWriteError(reply, for: id, delta: delta)
    }

    private func handleWriteSuccess(
        state: ScreenStateResponse,
        for id: String,
        delta: ScreenWriteDelta,
        openPlayWindowOnSelfVideo: Bool
    ) async {
        let soundSupported = snapshots[id]?.access.hostSoundSupported ?? true
        let requestedSound = delta.audio == "self" || delta.audio == "picture"
        let silentSound = soundSupported && requestedSound && state.app != nil && state.audio.on == .none
        await applyState(state, for: id)
        updateCouldntPlaySound(for: id, failed: silentSound, videoHere: state.video == .selfDevice)
        if openPlayWindowOnSelfVideo,
           state.video == .selfDevice,
           ScreenDecisions.offerMatchesViewer(state.stream, viewerTagHex: viewerTagHex)
        {
            activePlaySession = .satellite(connectionId: id)
            playWindow.isOpen = true
            playWindowOpenConnectionId = id
            onOpenPlayWindow?()
        }
        updatePlayWindowAndMenuBar()
    }

    private func updateCouldntPlaySound(for id: String, failed: Bool, videoHere: Bool) {
        if failed {
            couldntPlaySoundTimers[id] = Date()
            var snap = snapshots[id] ?? PcScreenSnapshot(connectionId: id)
            snap.couldntPlaySound = true
            snapshots[id] = snap
            if !videoHere {
                deliverSoundEndedToast(.couldntPlaySound)
            }
        } else {
            couldntPlaySoundTimers.removeValue(forKey: id)
            if var snap = snapshots[id], snap.couldntPlaySound {
                snap.couldntPlaySound = false
                snapshots[id] = snap
            }
        }
    }

    private func handleWriteError(_ reply: ScreenStateReply, for id: String, delta: ScreenWriteDelta) {
        switch (reply.httpStatus, reply.error) {
        case (404, "unknownApp"):
            recordLocalEnding(.couldntStart, for: id)
        case (404, "unknownTarget"):
            handleUnknownCastTarget(targetId: delta.video, for: id)
        case (422, "nothingPlayable"):
            handleNothingPlayable(for: id, delta: delta)
        case (403, _):
            _ = handleScreenNotGrantedIfNeeded(
                operation: .fetchState,
                httpStatus: reply.httpStatus,
                code: reply.code,
                error: reply.error,
                for: id
            )
        default:
            if !reply.reachable {
                recordLocalEnding(.connectionLost, for: id)
            }
        }
        updatePlayWindowAndMenuBar()
    }

    private func handleNothingPlayable(for id: String, delta: ScreenWriteDelta) {
        if delta.audio == "self", delta.video == nil {
            updateCouldntPlaySound(for: id, failed: true, videoHere: false)
        } else {
            recordLocalEnding(.couldntShowScreen, for: id)
        }
    }

    private func handleUnknownCastTarget(targetId: String?, for id: String) {
        guard let targetId, var snap = snapshots[id] else { return }
        let rawId = targetId.hasPrefix("cast:") ? String(targetId.dropFirst("cast:".count)) : targetId
        let targetName = snap.targets.first { $0.id == targetId || $0.id == rawId }?.name ?? ""
        snap.targets.removeAll { $0.id == targetId || $0.id == rawId }
        snapshots[id] = snap
        onCastTargetGone?(CastTargetGoneNotice(connectionId: id, targetId: targetId, targetName: targetName))
        Task { @MainActor [weak self] in
            await self?.refreshTargetsNow(for: id)
        }
    }

    internal func applyState(_ state: ScreenStateResponse, for id: String) async {
        if let lastEpoch = lastAppliedScreenEpoch[id], state.epoch < lastEpoch {
            return
        }
        lastAppliedScreenEpoch[id] = state.epoch
        recordAppliedScreenSnapshot(state: state, for: id)
        if triggerOrphanCleanupIfNeeded(state: state, for: id) {
            updatePlayWindowAndMenuBar()
            return
        }
        handleSoundEndingNotice(state: state, for: id)
        await reconcileMediaSession(state: state, for: id)
        updatePlayWindowAndMenuBar()
    }

    private func recordAppliedScreenSnapshot(state: ScreenStateResponse, for id: String) {
        var snap = snapshots[id] ?? PcScreenSnapshot(connectionId: id)
        snap.state = state
        if let conn = wifi.connections[id] {
            snap.access = conn.screenAccess
        }
        reconcileSoundOffBanner(state: state, for: id, into: &snap)
        reconcileClosingTracker(state: state, for: id, into: &snap)
        if state.video == .selfDevice || state.audio.on == .selfDevice {
            snap.localEnding = nil
            localEndingTimers.removeValue(forKey: id)
        }
        snapshots[id] = snap
        wifi.store.rememberScreenApps(state.apps, for: id)
        refreshRememberedGrants()
    }

    private func triggerOrphanCleanupIfNeeded(state: ScreenStateResponse, for id: String) -> Bool {
        guard writeInFlightCount[id, default: 0] == 0,
              lastOrphanCleanupEpoch[id] != state.epoch,
              ScreenDecisions.isOrphanedSelfViewing(state: state, heldViewerTagHex: viewerTagHex),
              let cleanup = ScreenDecisions.orphanCleanupDelta(state: state) else
        {
            return false
        }
        lastOrphanCleanupEpoch[id] = state.epoch
        Task { @MainActor [weak self] in
            await self?.sendWrite(connectionId: id, delta: cleanup, openPlayWindowOnSelfVideo: false)
        }
        return true
    }

    private func handleSoundEndingNotice(state: ScreenStateResponse, for id: String) {
        guard let ended = state.ended, ended.what == .sound, lastNotifiedEndedEpoch[id] != ended.epoch else { return }
        lastNotifiedEndedEpoch[id] = ended.epoch
        let msg = ScreenDecisions.soundEndedMessage(reason: ended.reason)
        deliverSoundEndedToast(msg)
    }

    internal func deliverSoundEndedToast(_ message: SoundEndedMessage) {
        if isAppActive {
            onSoundEndedToast?(message)
        } else {
            pendingSoundEndedToast = message
            pendingSoundEndedToastAt = Date()
        }
    }

    private func stopOtherPcAudioIfNeeded(startingOn newId: String) async {
        guard let otherId = activeMediaConnectionId, otherId != newId else { return }
        let otherState = snapshots[otherId]?.state
        let clearVideo = otherState?.video == .selfDevice
        let clearAudio = otherState?.audio.on == .selfDevice && otherState?.audio.route == .device
        stopMediaSession(closeSocket: false)
        if clearVideo {
            if case .satellite(otherId) = activePlaySession {
                activePlaySession = .none
            }
            if playWindow.isOpen, playWindow.connectionId == otherId {
                closePlayWindowUI()
            }
        }
        guard clearVideo || clearAudio else { return }
        let delta = ScreenWriteDelta(video: clearVideo ? "none" : nil, audio: clearAudio ? "none" : nil)
        await sendWrite(connectionId: otherId, delta: delta, openPlayWindowOnSelfVideo: false)
    }

    internal func activeStreamId(for id: String) -> UInt32? {
        activeV8Streams[id]?.streamId ?? (activeMediaConnectionId == id ? activeSession?.streamId : nil)
    }
}
