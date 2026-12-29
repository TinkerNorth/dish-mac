// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.
//
// Play Window lifecycle, transactional cross-protocol handoff (MAC-P0-1),
// sleep/quit teardown, and Cast target polling on `ScreenCoordinator`.

import DishCore
import Foundation

package extension ScreenCoordinator {

    /// User closed the Play window (⌘W or Close button): stop picture (`video:"none"`).
    func handlePlayWindowClosed() {
        displayWake.setWindowState(visible: false, miniaturized: false)
        switch activePlaySession {
        case let .moonlight(moon):
            activePlaySession = .none
            userLocalSoundMuted = false
            liveSessionQuickSettings = nil
            setActiveDiagnostic(nil)
            playWindow.isOpen = false
            playWindowOpenConnectionId = nil
            reconcileTelemetryTicker()
            onMoonlightStopRequested?(moon.hostId)
        case let .satellite(id):
            activePlaySession = .none
            setActiveDiagnostic(nil)
            playWindow.isOpen = false
            playWindowOpenConnectionId = nil
            Task { @MainActor [weak self] in
                await self?.leaveStream(connectionId: id, keepSoundAlone: false)
            }
        case .none:
            guard let id = playWindow.connectionId else { return }
            playWindow.isOpen = false
            playWindowOpenConnectionId = nil
            Task { @MainActor [weak self] in
                await self?.leaveStream(connectionId: id, keepSoundAlone: false)
            }
        }
    }

    /// Transactional handoff awaited BEFORE starting a Moonlight stream: sends
    /// `POST /api/screen {"video":"none"}` to any active Satellite stream while
    /// preserving pinned Sound-Alone, eliminating dual decoders (MAC-P0-1).
    func prepareForMoonlightPlay(hostId: String) async {
        await stopActivePlaySessionIfNeeded(exceptConnectionId: hostId)
    }

    /// Opens the unified Play Window backed by a Moonlight / Sunshine / Apollo /
    /// Vibepollo / Wolf / Punktfunk RTP video + audio stream (D-98).
    func openMoonlightPlayWindow(_ context: MoonlightPlayContext) {
        releaseResidualSatelliteVideoBeforeMoonlight()
        activePlaySession = .moonlight(context)
        userLocalSoundMuted = false
        liveSessionQuickSettings = context.quickSettings
        liveReconfigureState = .idle
        liveReconfigureHelperNote = nil
        resetDiagnosticsForNewStream()
        frameMailbox.pacingMode = context.quickSettings.pacingMode
        playWindow = makeInitialMoonlightPlayFacts(context)
        playWindowOpenConnectionId = context.hostId
        displayWake.setReceivingPicture(true)
        onOpenPlayWindow?()
        reconcileTelemetryTicker()
    }

    /// Closes an active Moonlight Play Window after cancelling the remote app (`/cancel`).
    func closeMoonlightPlayWindow(hostId: String) {
        guard activeMoonlightContext?.hostId == hostId else { return }
        activePlaySession = .none
        userLocalSoundMuted = false
        liveSessionQuickSettings = nil
        liveReconfigureState = .idle
        liveReconfigureHelperNote = nil
        setActiveDiagnostic(nil)
        closePlayWindowUI()
    }

    /// Stops any local media session for `id` and returns the screen delta to send
    /// before forgetting the PC (including stopping a Cast picture Dish sent, D-91).
    func stopDeltaForForget(connectionId id: String) -> ScreenWriteDelta? {
        let state = snapshots[id]?.state
        if activeMediaConnectionId == id {
            stopMediaSession(closeSocket: false)
            if case .satellite(id) = activePlaySession {
                activePlaySession = .none
            }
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

    /// Cleanly suspends active media sessions (Satellite and Moonlight) when the Mac goes to sleep.
    func handleSystemSleep() {
        if case let .moonlight(context) = activePlaySession {
            activePlaySession = .none
            userLocalSoundMuted = false
            liveSessionQuickSettings = nil
            setActiveDiagnostic(nil)
            onMoonlightStopRequested?(context.hostId)
            closePlayWindowUI()
        }
        stopMediaSession(closeSocket: false)
        if case .satellite = activePlaySession {
            activePlaySession = .none
            setActiveDiagnostic(nil)
            closePlayWindowUI()
        }
        displayWake.release()
        updatePlayWindowAndMenuBar()
    }

    /// Track Play window visibility & miniaturization for D-94 display-sleep hold.
    func setPlayWindowVisibility(visible: Bool, miniaturized: Bool) {
        displayWake.setWindowState(visible: visible, miniaturized: miniaturized)
    }

    /// Applies the resolved `AppLifecycleState.shouldHoldDisplayWake` state (`APP-EDGE-26..28`).
    func setPlayWindowDisplayWakeActive(_ active: Bool) {
        displayWake.setWindowState(visible: active, miniaturized: false)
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
                await refreshTargetsNow(for: id)
                try? await Task.sleep(nanoseconds: 2_000_000_000)
            }
        }
    }

    /// True when quitting Dish requires flushing a `POST /api/screen` or v8 `DELETE` stop before exiting.
    var hasActiveScreenToFlushOnQuit: Bool {
        quitStopDelta() != nil || !activeV8StreamIds.isEmpty || activeMoonlightContext != nil
    }

    /// Quitting Dish stops any active picture or sound held by this Mac and awaits
    /// the v8 `DELETE ?stopApp=false` or v6/v7 `POST /api/screen` write before exiting.
    func flushStopForQuit() async {
        if case let .moonlight(context) = activePlaySession {
            activePlaySession = .none
            userLocalSoundMuted = false
            onMoonlightStopRequested?(context.hostId)
        }
        let v8Streams = activeV8StreamIds
        activeV8StreamIds.removeAll()
        activeV8StreamDetails.removeAll()
        activeV8AudioRoutes.removeAll()
        activeV8AudioChannels.removeAll()
        activeV8CapturedChannels.removeAll()
        let pending = quitStopDelta()
        if case .satellite = activePlaySession {
            activePlaySession = .none
        }
        stopMediaSession(closeSocket: true)
        displayWake.release()
        nowPlaying.update(state: .inactive, onPlay: {}, onPause: {})
        for (cid, sid) in v8Streams {
            _ = await wifi.deleteScreenStream(for: cid, streamId: sid, stopApp: false)
        }
        if let pending, v8Streams[pending.connectionId] == nil {
            _ = await wifi.writeScreenDelta(for: pending.connectionId, delta: pending.delta)
        }
    }

    /// Synchronous fallback for `willTerminate` when `flushStopForQuit()` did not run.
    func stopAllForQuit() {
        if case let .moonlight(context) = activePlaySession {
            activePlaySession = .none
            userLocalSoundMuted = false
            onMoonlightStopRequested?(context.hostId)
        }
        let v8Streams = activeV8StreamIds
        activeV8StreamIds.removeAll()
        activeV8StreamDetails.removeAll()
        activeV8AudioRoutes.removeAll()
        activeV8AudioChannels.removeAll()
        activeV8CapturedChannels.removeAll()
        let pending = quitStopDelta()
        if case .satellite = activePlaySession {
            activePlaySession = .none
        }
        stopMediaSession(closeSocket: true)
        displayWake.release()
        nowPlaying.update(state: .inactive, onPlay: {}, onPause: {})
        guard !v8Streams.isEmpty || pending != nil else { return }
        Task { @MainActor [weak self] in
            guard let self else { return }
            for (cid, sid) in v8Streams {
                _ = await wifi.deleteScreenStream(for: cid, streamId: sid, stopApp: false)
            }
            if let pending, v8Streams[pending.connectionId] == nil {
                _ = await wifi.writeScreenDelta(for: pending.connectionId, delta: pending.delta)
            }
        }
    }

    /// Transactional handoff before opening a Play session on `newId` (MAC-P0-1):
    /// stops Moonlight cleanly before Satellite starts, or sends `POST /api/screen {"video":"none"}`
    /// to Satellite before Moonlight/another Satellite starts while preserving pinned Sound-Alone.
    func stopActivePlaySessionIfNeeded(exceptConnectionId newId: String?) async {
        switch activePlaySession {
        case .none:
            break
        case let .moonlight(context) where context.hostId != newId:
            activePlaySession = .none
            liveSessionQuickSettings = nil
            userLocalSoundMuted = false
            setActiveDiagnostic(nil)
            onMoonlightStopRequested?(context.hostId)
            frameMailbox.clear()
        case let .satellite(satId) where satId != newId:
            await stopSatellitePicturePreservingSoundAlone(connectionId: satId)
        case .moonlight, .satellite:
            break
        }
    }
}

private extension ScreenCoordinator {
    func releaseResidualSatelliteVideoBeforeMoonlight() {
        if case let .satellite(satId) = activePlaySession {
            let satState = snapshots[satId]?.state
            let keepSoundAlone = satState?.audio.on == .selfDevice && satState?.audio.route == .device
            if !keepSoundAlone {
                stopMediaSession(closeSocket: false)
            }
            if satState?.video == .selfDevice {
                Task { @MainActor [weak self] in
                    await self?.sendWrite(
                        connectionId: satId,
                        delta: ScreenWriteDelta(video: "none"),
                        openPlayWindowOnSelfVideo: false
                    )
                }
            }
            frameMailbox.clear()
        } else if let satId = activeMediaConnectionId {
            let satState = snapshots[satId]?.state
            let keepSoundAlone = satState?.audio.on == .selfDevice && satState?.audio.route == .device
            if !keepSoundAlone {
                stopMediaSession(closeSocket: false)
            }
        }
    }

    func makeInitialMoonlightPlayFacts(_ context: MoonlightPlayContext) -> PlayWindowFacts {
        let preferredMode: ScreenSessionMode? = switch context.quickSettings.sessionMode {
        case .auto: nil
        case .game: .game
        case .desktop: .desktop
        }
        let mode = sessionModeOverrides[context.hostId] ?? preferredMode ?? (context.isDesktop ? .desktop : .game)
        return PlayWindowFacts(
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
            swapCommandControl: wifi.store.swapCommandControl(for: context.hostId),
            audioStream: PlayAudioStreamFacts(receivingSound: true, locallyMuted: false)
        )
    }

    func stopSatellitePicturePreservingSoundAlone(connectionId id: String) async {
        let otherState = snapshots[id]?.state
        let clearVideo = otherState?.video == .selfDevice
        let keepSoundAlone = otherState?.audio.on == .selfDevice && otherState?.audio.route == .device
        let v8Id = activeV8StreamIds.removeValue(forKey: id)
        activeV8StreamDetails.removeValue(forKey: id)
        activePlaySession = .none
        setActiveDiagnostic(nil)
        if !keepSoundAlone, activeMediaConnectionId == id {
            stopMediaSession(closeSocket: false)
        }
        frameMailbox.clear()
        if playWindow.isOpen, playWindow.connectionId == id {
            closePlayWindowUI()
        }
        if let v8Id {
            _ = await wifi.deleteScreenStream(for: id, streamId: v8Id, stopApp: false)
            return
        }
        guard clearVideo else { return }
        await sendWrite(connectionId: id, delta: ScreenWriteDelta(video: "none"), openPlayWindowOnSelfVideo: false)
    }

    func quitStopDelta() -> (connectionId: String, delta: ScreenWriteDelta)? {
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
}
