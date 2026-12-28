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
        guard let reply = await wifi.fetchScreenState(for: id) else { return }
        if reply.httpStatus == 403 {
            wifi.store.markScreenRevoked(for: id)
            refreshRememberedGrants()
            if let conn = wifi.connections[id] {
                syncAccess(for: id, conn: conn)
            }
            return
        }
        guard let state = reply.state else { return }
        await applyState(state, for: id)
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
            await stopOtherPcIfNeeded(startingOn: id)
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
        await stopOtherPcIfNeeded(startingOn: id)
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
            await stopOtherPcIfNeeded(startingOn: id)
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

    /// User closed the Play window (⌘W or Close button): stop picture (`video:"none"`).
    func handlePlayWindowClosed() {
        displayWake.setWindowState(visible: false, miniaturized: false)
        if let moon = activeMoonlightPlay {
            activeMoonlightPlay = nil
            playWindow.isOpen = false
            playWindowOpenConnectionId = nil
            reconcileTelemetryTicker()
            onMoonlightStopRequested?(moon.hostId)
            return
        }
        guard let id = playWindow.connectionId else { return }
        playWindow.isOpen = false
        playWindowOpenConnectionId = nil
        Task { @MainActor [weak self] in
            await self?.stopPicture(connectionId: id, alsoStopSoundHere: false)
        }
    }

    /// Opens the unified Play Window backed by a Moonlight / Sunshine / Apollo /
    /// Vibepollo / Wolf / Punktfunk RTP video + audio stream (D-98).
    func openMoonlightPlayWindow(_ context: MoonlightPlayContext) {
        stopMediaSession(closeSocket: false)
        activeMoonlightPlay = context
        liveSessionQuickSettings = context.quickSettings
        liveReconfigureState = .idle
        liveReconfigureHelperNote = nil
        frameMailbox.pacingMode = context.quickSettings.pacingMode
        let preferredMode: ScreenSessionMode? = switch context.quickSettings.sessionMode {
        case .auto: nil
        case .game: .game
        case .desktop: .desktop
        }
        let mode = sessionModeOverrides[context.hostId] ?? preferredMode ?? (context.isDesktop ? .desktop : .game)
        playWindow = PlayWindowFacts(
            isOpen: true,
            connectionId: context.hostId,
            pcName: context.pcName,
            appId: context.appId,
            appName: context.appName,
            isDesktop: context.isDesktop,
            isStarting: false,
            isStoppedResponding: false,
            isCaptureBlocked: false,
            hasFirstPicture: false,
            audioRoute: .picture,
            audioOn: .selfDevice,
            hostSoundSupported: true,
            sessionMode: mode,
            isMoonlight: true,
            switchableApps: context.switchableApps,
            quickSettings: context.quickSettings,
            liveReconfigureState: .idle,
            liveReconfigureHelperNote: nil,
            hostCapabilities: hostCapabilityGateProvider(context.hostId),
            displayMetrics: displayMetricsProvider(),
            clipboardSyncEnabled: wifi.store.clipboardSyncEnabled(for: context.hostId),
            swapCommandControl: wifi.store.swapCommandControl(for: context.hostId)
        )
        playWindowOpenConnectionId = context.hostId
        displayWake.setReceivingPicture(true)
        onOpenPlayWindow?()
        reconcileTelemetryTicker()
    }

    /// Closes an active Moonlight Play Window after cancelling the remote app (`/cancel`).
    func closeMoonlightPlayWindow(hostId: String) {
        guard activeMoonlightPlay?.hostId == hostId else { return }
        activeMoonlightPlay = nil
        liveSessionQuickSettings = nil
        liveReconfigureState = .idle
        liveReconfigureHelperNote = nil
        closePlayWindowUI()
    }

    /// Stops any local media session for `id` and returns the screen delta to send
    /// before forgetting the PC (including stopping a Cast picture Dish sent, D-91).
    func stopDeltaForForget(connectionId id: String) -> ScreenWriteDelta? {
        let state = snapshots[id]?.state
        if activeMediaConnectionId == id {
            stopMediaSession(closeSocket: false)
            if playWindow.isOpen, playWindow.connectionId == id {
                closePlayWindowUI()
            }
            updatePlayWindowAndMenuBar()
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

    /// Cleanly suspends active media sessions when the Mac goes to sleep.
    func handleSystemSleep() {
        stopMediaSession(closeSocket: false)
        displayWake.release()
        updatePlayWindowAndMenuBar()
    }

    /// Track Play window visibility & miniaturization for D-94 display-sleep hold.
    func setPlayWindowVisibility(visible: Bool, miniaturized: Bool) {
        displayWake.setWindowState(visible: visible, miniaturized: miniaturized)
    }

    /// Track Dish foreground activation so background sound-ended toasts surface once.
    func setAppActive(_ active: Bool) {
        isAppActive = active
        if active, let toast = pendingSoundEndedToast {
            let expired = pendingSoundEndedToastAt.map { Date().timeIntervalSince($0) >= 600 } ?? false
            pendingSoundEndedToast = nil
            pendingSoundEndedToastAt = nil
            if !expired {
                onSoundEndedToast?(toast)
            }
        }
    }

    /// Cancel any pending offline/connecting tile press (e.g. navigating away from Home).
    func cancelPendingTilePress() {
        guard let pending = pendingTilePress else { return }
        pendingTilePress = nil
        updatePendingTileState(connectionId: pending.connectionId, appId: nil)
    }

    /// Start or stop the 2 s Cast targets poll while a PC's `Show on` picker is open.
    func setTargetsPolling(connectionId id: String?) {
        guard targetsPollConnectionId != id else { return }
        targetsPollTask?.cancel()
        targetsPollTask = nil
        targetsPollConnectionId = id
        guard let id else { return }
        targetsPollTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                if let reply = await wifi.fetchScreenTargets(for: id), let body = reply.response {
                    var snap = snapshots[id] ?? PcScreenSnapshot(connectionId: id)
                    snap.targets = body.targets
                    snap.targetsSearching = body.searching
                    snapshots[id] = snap
                }
                try? await Task.sleep(nanoseconds: 2_000_000_000)
            }
        }
    }

    /// True when quitting Dish requires flushing a `POST /api/screen` stop delta.
    var hasActiveScreenToFlushOnQuit: Bool {
        quitStopDelta() != nil
    }

    /// Quitting Dish stops any active picture or sound held by this Mac and awaits
    /// the `POST /api/screen` write so Satellite learns before the process exits.
    func flushStopForQuit() async {
        let pending = quitStopDelta()
        stopMediaSession(closeSocket: true)
        displayWake.release()
        nowPlaying.update(state: .inactive, onPlay: {}, onPause: {})
        guard let pending else { return }
        _ = await wifi.writeScreenDelta(for: pending.connectionId, delta: pending.delta)
    }

    /// Synchronous fallback for `willTerminate` when `flushStopForQuit()` did not run.
    func stopAllForQuit() {
        let pending = quitStopDelta()
        stopMediaSession(closeSocket: true)
        displayWake.release()
        nowPlaying.update(state: .inactive, onPlay: {}, onPause: {})
        guard let pending else { return }
        Task { @MainActor [weak self] in
            _ = await self?.wifi.writeScreenDelta(for: pending.connectionId, delta: pending.delta)
        }
    }

    private func quitStopDelta() -> (connectionId: String, delta: ScreenWriteDelta)? {
        guard let activeId = activeMediaConnectionId,
              let activeState = snapshots[activeId]?.state else
        {
            return nil
        }
        let clearVideo = activeState.video == .selfDevice
        let clearAudio = activeState.audio.on == .selfDevice && activeState.audio.route == .device
        guard clearVideo || clearAudio else { return nil }
        return (activeId, ScreenWriteDelta(video: clearVideo ? "none" : nil, audio: clearAudio ? "none" : nil))
    }

    // MARK: - Internal convergence

    internal func sendWrite(connectionId id: String, delta: ScreenWriteDelta, openPlayWindowOnSelfVideo: Bool) async {
        writeInFlightCount[id, default: 0] += 1
        defer {
            let remaining = (writeInFlightCount[id] ?? 1) - 1
            writeInFlightCount[id] = remaining > 0 ? remaining : nil
        }
        guard let reply = await wifi.writeScreenDelta(for: id, delta: delta) else {
            recordLocalEnding(.connectionLost, for: id)
            return
        }
        if reply.httpStatus == 200, let state = reply.state {
            let soundSupported = snapshots[id]?.access.hostSoundSupported ?? true
            let requestedSound = delta.audio == "self" || delta.audio == "picture"
            let silentSound = soundSupported && requestedSound && state.app != nil && state.audio.on == .none
            await applyState(state, for: id)
            updateCouldntPlaySound(for: id, failed: silentSound, videoHere: state.video == .selfDevice)
            if openPlayWindowOnSelfVideo,
               state.video == .selfDevice,
               ScreenDecisions.offerMatchesViewer(state.stream, viewerTagHex: viewerTagHex)
            {
                playWindow.isOpen = true
                playWindowOpenConnectionId = id
                onOpenPlayWindow?()
            }
            updatePlayWindowAndMenuBar()
            return
        }
        handleWriteError(reply, for: id, delta: delta)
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
            if let targetId = delta.video, var snap = snapshots[id] {
                snap.targets.removeAll { $0.id == targetId }
                snapshots[id] = snap
            }
        case (422, "nothingPlayable"):
            if delta.audio == "self", delta.video == nil {
                updateCouldntPlaySound(for: id, failed: true, videoHere: false)
            } else {
                recordLocalEnding(.couldntShowScreen, for: id)
            }
        case (403, _):
            wifi.store.markScreenRevoked(for: id)
            refreshRememberedGrants()
            if let conn = wifi.connections[id] {
                syncAccess(for: id, conn: conn)
            }
        default:
            if !reply.reachable {
                recordLocalEnding(.connectionLost, for: id)
            }
        }
        updatePlayWindowAndMenuBar()
    }

    internal func applyState(_ state: ScreenStateResponse, for id: String) async {
        if let lastEpoch = lastAppliedScreenEpoch[id], state.epoch < lastEpoch {
            return
        }
        lastAppliedScreenEpoch[id] = state.epoch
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

        // Orphaned self-viewing cleanup (once per epoch, only when no write is in flight).
        if writeInFlightCount[id, default: 0] == 0,
           lastOrphanCleanupEpoch[id] != state.epoch,
           ScreenDecisions.isOrphanedSelfViewing(state: state, heldViewerTagHex: viewerTagHex),
           let cleanup = ScreenDecisions.orphanCleanupDelta(state: state)
        {
            lastOrphanCleanupEpoch[id] = state.epoch
            Task { @MainActor [weak self] in
                await self?.sendWrite(connectionId: id, delta: cleanup, openPlayWindowOnSelfVideo: false)
            }
            updatePlayWindowAndMenuBar()
            return
        }

        handleSoundEndingNotice(state: state, for: id)
        await reconcileMediaSession(state: state, for: id)
        updatePlayWindowAndMenuBar()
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

    private func stopOtherPcIfNeeded(startingOn newId: String) async {
        guard let otherId = activeMediaConnectionId, otherId != newId else { return }
        let otherState = snapshots[otherId]?.state
        let clearVideo = otherState?.video == .selfDevice
        let clearAudio = otherState?.audio.on == .selfDevice && otherState?.audio.route == .device
        stopMediaSession(closeSocket: false)
        if clearVideo, playWindow.isOpen, playWindow.connectionId == otherId {
            closePlayWindowUI()
        }
        guard clearVideo || clearAudio else { return }
        let delta = ScreenWriteDelta(video: clearVideo ? "none" : nil, audio: clearAudio ? "none" : nil)
        await sendWrite(connectionId: otherId, delta: delta, openPlayWindowOnSelfVideo: false)
    }

    internal func activeStreamId(for id: String) -> UInt32? {
        activeMediaConnectionId == id ? activeSession?.streamId : nil
    }
}
