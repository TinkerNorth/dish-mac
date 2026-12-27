// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.
//
// Media session reconciliation, Play window / menu-bar fact synthesis, and
// Now Playing synchronization for `ScreenCoordinator`.

import DishCore
import Foundation
import Security

extension ScreenCoordinator {

    // MARK: - Telemetry ticker & viewer identity

    func setTelemetryHudEnabled(_ enabled: Bool) {
        guard telemetryHudEnabled != enabled else { return }
        telemetryHudEnabled = enabled
        reconcileTelemetryTicker()
    }

    func reconcileTelemetryTicker() {
        let hasLiveMedia = activeSession != nil || activeMoonlightPlay != nil
        let shouldRun = telemetryHudEnabled && playWindow.isOpen && hasLiveMedia
        if shouldRun {
            refreshPlayTelemetrySnapshot()
            guard telemetryTickTask == nil else { return }
            telemetryTickTask = Task { @MainActor [weak self] in
                while !Task.isCancelled {
                    try? await Task.sleep(nanoseconds: 500_000_000)
                    guard !Task.isCancelled, let self else { return }
                    refreshPlayTelemetrySnapshot()
                }
            }
        } else {
            telemetryTickTask?.cancel()
            telemetryTickTask = nil
        }
    }

    func ensureViewer() -> (socket: MediaUdpSocket, salt: Data, tagHex: String)? {
        if let socket = viewerSocket, let salt = viewerSalt, let tag = viewerTagHex {
            return (socket, salt, tag)
        }
        guard let socket = MediaUdpSocket() else { return nil }
        var bytes = [UInt8](repeating: 0, count: ScreenMediaConstants.saltBytes)
        let rc = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        guard rc == errSecSuccess else {
            socket.close()
            return nil
        }
        let salt = Data(bytes)
        let tagHex = MediaCrypto.viewerTagHex(viewerSalt: salt)
        viewerSocket = socket
        viewerSalt = salt
        viewerTagHex = tagHex
        return (socket, salt, tagHex)
    }

    func viewerDescriptor() -> ScreenViewerDescriptor? {
        guard let viewer = ensureViewer() else { return nil }
        let metrics = displayMetricsProvider()
        return ScreenViewerProbe.descriptor(
            port: viewer.socket.localPort,
            viewerSaltHex: hexEncodeLower(viewer.salt),
            displayWidth: metrics.width,
            displayHeight: metrics.height,
            refreshHz: metrics.refreshHz,
            displaySupportsHdr10: metrics.supportsHdr10,
            maxLuminanceNits: metrics.maxLuminanceNits
        )
    }

    func stopMediaSession(closeSocket: Bool) {
        let retiringSession = activeSession
        activeSession = nil
        activeMediaConnectionId = nil
        displayWake.setReceivingPicture(false)
        var retiringSocket: MediaUdpSocket?
        if closeSocket {
            for task in openingStreamTasks.values {
                task.cancel()
            }
            openingStreamTasks.removeAll()
            retiringSocket = viewerSocket
            viewerSocket = nil
            viewerSalt = nil
            viewerTagHex = nil
            openedStreamKeys.removeAll()
            derivedStreamKeys.removeAll()
        }
        if let retiringSession {
            let socketToClose = retiringSocket
            retiringSession.stopAsync {
                socketToClose?.close()
            }
        } else if let retiringSocket {
            ScreenMediaSession.closeSocketAsync(retiringSocket)
        }
    }

    // MARK: - Connection link & grant edge handling

    func handleConnectionObserved(id: String, conn: WifiConnection) {
        syncAccess(for: id, conn: conn)
        refreshRememberedGrants()
        if conn.screenAccess.screenGranted {
            sessionVisiblePlayIds.insert(id)
        }
        let previous = observedConnections[id]
        let current = ObservedConnectionState(state: conn.state, screenGranted: conn.screenAccess.screenGranted)
        guard current != previous else { return }
        observedConnections[id] = current

        let wasLiveSession = previous?.state == .live || previous?.state == .faltering
        let isLiveSession = current.state == .live || current.state == .faltering

        if current.state == .live, current.screenGranted, !(previous?.state == .live && previous?.screenGranted == true) {
            Task { @MainActor [weak self] in
                await self?.handleEnteredLiveGranted(connectionId: id)
            }
        } else if wasLiveSession, !isLiveSession {
            handleLeftLiveSession(connectionId: id)
        } else if !current.screenGranted, previous?.screenGranted == true {
            handleGrantRevoked(connectionId: id)
        } else if current.state == .idle || current.state == .stale, previous?.state == .linking {
            clearPendingTilePress(for: id)
        }
        updatePlayWindowAndMenuBar()
    }

    private func handleEnteredLiveGranted(connectionId id: String) async {
        await refresh(connectionId: id)
        if let pending = pendingTilePress, pending.connectionId == id {
            pendingTilePress = nil
            updatePendingTileState(connectionId: id, appId: nil)
            await playApp(connectionId: id, appId: pending.appId)
        }
    }

    private func handleLeftLiveSession(connectionId id: String) {
        lastAppliedScreenEpoch.removeValue(forKey: id)
        lastOrphanCleanupEpoch.removeValue(forKey: id)
        let wasHoldingVideoHere = activeMediaConnectionId == id
            && activeSession?.hasVideo == true
            && snapshots[id]?.state?.video == .selfDevice
        let wasHoldingSoundAlone = activeMediaConnectionId == id
            && !wasHoldingVideoHere
            && snapshots[id]?.state?.audio.on == .selfDevice
        if activeMediaConnectionId == id {
            stopMediaSession(closeSocket: false)
            if playWindow.isOpen, playWindow.connectionId == id {
                closePlayWindowUI()
            }
        }
        if pausedSoundConnectionId == id {
            pausedSoundConnectionId = nil
        }
        if wasHoldingVideoHere {
            recordLocalEnding(.connectionLost, for: id)
        } else if wasHoldingSoundAlone {
            deliverSoundEndedToast(.soundConnectionLost)
        }
        clearPendingTilePress(for: id)
    }

    private func handleGrantRevoked(connectionId id: String) {
        if activeMediaConnectionId == id {
            stopMediaSession(closeSocket: false)
            if playWindow.isOpen, playWindow.connectionId == id {
                closePlayWindowUI()
            }
        }
        if pausedSoundConnectionId == id {
            pausedSoundConnectionId = nil
        }
        clearPendingTilePress(for: id)
    }

    private func clearPendingTilePress(for id: String) {
        if let pending = pendingTilePress, pending.connectionId == id {
            pendingTilePress = nil
            updatePendingTileState(connectionId: id, appId: nil)
        }
    }

    // MARK: - Media session reconciliation

    func reconcileMediaSession(state: ScreenStateResponse, for id: String) async {
        guard let offer = state.stream,
              ScreenDecisions.offerMatchesViewer(offer, viewerTagHex: viewerTagHex),
              state.video == .selfDevice || state.audio.on == .selfDevice else
        {
            if activeMediaConnectionId == id {
                stopMediaSession(closeSocket: false)
                if playWindow.isOpen, playWindow.connectionId == id {
                    closePlayWindowUI()
                }
            }
            return
        }

        if let live = activeSession, activeMediaConnectionId == id, live.streamId == offer.id {
            let hadVideo = live.hasVideo
            live.updateTracks(video: offer.video, audioEnabled: offer.audio != nil, captureStrategy: offer.captureStrategy)
            displayWake.setReceivingPicture(offer.video != nil)
            if offer.video != nil, !hadVideo || !playWindow.isOpen {
                playWindow.isOpen = true
                playWindowOpenConnectionId = id
                if state.audio.route == .off {
                    armSoundOffBanner(for: id)
                }
                onOpenPlayWindow?()
            } else if offer.video == nil, playWindow.isOpen, playWindow.connectionId == id {
                closePlayWindowUI()
            }
            reconcileTelemetryTicker()
            return
        }

        let streamKey = OpenedStreamKey(connectionId: id, streamId: offer.id)
        if let inFlight = openingStreamTasks[streamKey] {
            await inFlight.value
            return
        }
        guard !openedStreamKeys.contains(streamKey) else { return }
        openedStreamKeys.insert(streamKey)
        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            await openNewMediaSession(offer: offer, for: id, streamKey: streamKey)
            openingStreamTasks.removeValue(forKey: streamKey)
        }
        openingStreamTasks[streamKey] = task
        await task.value
    }

    private func openNewMediaSession(offer: ScreenStreamOffer, for id: String, streamKey: OpenedStreamKey) async {
        guard let target = await wifi.screenRestTarget(for: id),
              let viewer = ensureViewer(),
              let latestState = snapshots[id]?.state,
              let latestOffer = latestState.stream,
              latestOffer.id == offer.id,
              ScreenDecisions.offerMatchesViewer(latestOffer, viewerTagHex: viewer.tagHex),
              latestState.video == .selfDevice || latestState.audio.on == .selfDevice,
              !derivedStreamKeys.contains(streamKey) else
        {
            return
        }
        derivedStreamKeys.insert(streamKey)
        pausedSoundConnectionId = nil
        stopMediaSession(closeSocket: false)
        guard let session = ScreenMediaSession(
            offer: latestOffer,
            hostAddress: target.ip,
            pairingKeyData: target.pairingKeyData,
            viewerSalt: viewer.salt,
            socket: viewer.socket,
            frameMailbox: frameMailbox,
            audioPlayerFactory: audioPlayerFactory,
            callbacks: makeMediaCallbacks(connectionId: id, streamId: latestOffer.id)
        ) else {
            recordLocalEnding(.couldntShowScreen, for: id)
            return
        }
        activeSession = session
        activeMediaConnectionId = id
        onSessionCreated?(id, latestOffer.id)
        displayWake.setReceivingPicture(latestOffer.video != nil)
        session.startAsync()
        if latestOffer.video != nil, !playWindow.isOpen {
            playWindow.isOpen = true
            playWindowOpenConnectionId = id
            if latestState.audio.route == .off {
                armSoundOffBanner(for: id)
            }
            onOpenPlayWindow?()
        }
        reconcileTelemetryTicker()
    }

    private func makeMediaCallbacks(connectionId id: String, streamId: UInt32) -> ScreenMediaCallbacks {
        ScreenMediaCallbacks(
            onEnded: { [weak self] reason in
                Task { @MainActor [weak self] in
                    guard let self, activeSession?.streamId == streamId else { return }
                    stopMediaSession(closeSocket: false)
                    if reason != .restarted, playWindow.isOpen, playWindow.connectionId == id {
                        closePlayWindowUI()
                    }
                    await refresh(connectionId: id)
                }
            },
            onNeedsRestRefresh: { [weak self] in
                Task { @MainActor [weak self] in
                    await self?.refresh(connectionId: id)
                }
            },
            onAudioOutputLost: { [weak self] in
                Task { @MainActor [weak self] in
                    guard let self, activeMediaConnectionId == id else { return }
                    await setSoundOff(connectionId: id, keepNowPlayingPaused: menuBarSound.isHoldingSoundAlone)
                }
            },
            onFatalDecoderError: { [weak self] in
                Task { @MainActor [weak self] in
                    guard let self, activeSession?.streamId == streamId else { return }
                    recordLocalEnding(.couldntShowScreen, for: id)
                    await stopPicture(connectionId: id, alsoStopSoundHere: false)
                }
            }
        )
    }

    func updatePlayWindowAndMenuBar() {
        let activeId = activeMediaConnectionId
        let activeSnap = activeId.flatMap { snapshots[$0] }
        let activeState = activeSnap?.state
        let telemetry = currentTelemetrySnapshot(activeSnap: activeSnap, activeState: activeState)
        if playTelemetry != telemetry {
            playTelemetry = telemetry
        }
        let conn = activeId.flatMap { wifi.connections[$0] }
        let pcName: String = if let server = conn?.server {
            server.name.isEmpty ? server.ip : server.name
        } else {
            ""
        }

        let holdingVideoHere = activeState?.video == .selfDevice && activeSession?.hasVideo == true
        let holdingSoundAlone = activeState?.audio.on == .selfDevice && !holdingVideoHere

        let nextMenuBar = MenuBarSoundFacts(
            connectionId: holdingSoundAlone ? activeId : nil,
            pcName: holdingSoundAlone ? pcName : nil,
            isHoldingSoundAlone: holdingSoundAlone
        )
        if menuBarSound != nextMenuBar {
            menuBarSound = nextMenuBar
        }

        let nextWindow = buildPlayWindowFacts(
            activeId: activeId,
            activeSnap: activeSnap,
            activeState: activeState,
            conn: conn,
            pcName: pcName,
            holdingVideoHere: holdingVideoHere,
            telemetry: telemetry
        )
        if playWindow != nextWindow {
            playWindow = nextWindow
        }
        let nextOpenId = nextWindow.isOpen ? nextWindow.connectionId : nil
        if playWindowOpenConnectionId != nextOpenId {
            playWindowOpenConnectionId = nextOpenId
        }
        reconcileTelemetryTicker()
        syncNowPlaying(holdingSoundAlone: holdingSoundAlone, activeId: activeId)
    }

    func refreshPlayTelemetrySnapshot() {
        if let moon = activeMoonlightPlay,
           let (summary, perStage) = moonlightTelemetryProvider?(moon.hostId)
        {
            if playTelemetry != summary {
                playTelemetry = summary
            }
            if playPerStageTelemetry != perStage {
                playPerStageTelemetry = perStage
            }
            return
        }
        let activeId = activeMediaConnectionId
        let activeSnap = activeId.flatMap { snapshots[$0] }
        let next = currentTelemetrySnapshot(activeSnap: activeSnap, activeState: activeSnap?.state)
        if playTelemetry != next {
            playTelemetry = next
        }
        let nextPerStage = perStageTelemetrySnapshot()
        if playPerStageTelemetry != nextPerStage {
            playPerStageTelemetry = nextPerStage
        }
    }

    private func currentTelemetrySnapshot(
        activeSnap: PcScreenSnapshot?,
        activeState: ScreenStateResponse?
    ) -> ScreenMediaTelemetry {
        let audioState = resolveTelemetryAudioState(
            hostSoundSupported: activeSnap?.access.hostSoundSupported ?? true,
            audio: activeState?.audio
        )
        return activeSession?.telemetrySnapshot(audioState: audioState) ?? ScreenMediaTelemetry(audioState: audioState)
    }

    private func resolveTelemetryAudioState(
        hostSoundSupported: Bool,
        audio: ScreenAudioState?
    ) -> ScreenTelemetryAudioState {
        guard hostSoundSupported, let audio else { return .noSound }
        if audio.route == .off {
            return .soundOff
        }
        switch audio.on {
        case .selfDevice: return .soundOn
        case .other, .cast: return .soundElsewhere
        case .none: return .noSound
        }
    }

    private func buildPlayWindowFacts(
        activeId: String?,
        activeSnap: PcScreenSnapshot?,
        activeState: ScreenStateResponse?,
        conn: WifiConnection?,
        pcName: String,
        holdingVideoHere: Bool,
        telemetry: ScreenMediaTelemetry
    ) -> PlayWindowFacts {
        let currentApp = activeState?.app
        let appRecord = currentApp.flatMap { cur in activeState?.apps.first(where: { $0.id == cur.id }) }
        let closingName: String? = activeSnap?.closingAppId.flatMap { cid in
            activeState?.apps.first(where: { $0.id == cid })?.name
        }
        let isDesktop = (appRecord?.kind ?? .desktop) == .desktop
        let defaultMode: ScreenSessionMode = activeState?.sessionMode ?? (isDesktop ? .desktop : .game)
        let effectiveMode = activeId.flatMap { sessionModeOverrides[$0] } ?? defaultMode
        let savedQuick = activeId.map { wifi.store.quickSettings(for: $0) } ?? StreamQuickSettings()
        let clipSync = activeId.map { wifi.store.clipboardSyncEnabled(for: $0) } ?? false
        let swapCmd = activeId.map { wifi.store.swapCommandControl(for: $0) } ?? false
        return PlayWindowFacts(
            isOpen: playWindow.isOpen && holdingVideoHere,
            connectionId: holdingVideoHere ? activeId : nil,
            pcName: pcName,
            appId: currentApp?.id,
            appName: appRecord?.name ?? "",
            isDesktop: isDesktop,
            isStarting: currentApp?.state == .starting,
            isStoppedResponding: telemetry.isStalled || conn?.state == .faltering,
            isCaptureBlocked: telemetry.isCaptureBlocked,
            hasFirstPicture: telemetry.hasFirstPicture,
            closingAppName: closingName,
            stillRunningAppId: activeSnap?.stillRunningAppId,
            stillRunningAppName: activeSnap?.stillRunningAppName,
            audioRoute: activeState?.audio.route,
            audioOn: activeState?.audio.on ?? .none,
            hostSoundSupported: activeSnap?.access.hostSoundSupported ?? true,
            couldntPlaySound: activeSnap?.couldntPlaySound ?? false,
            soundOffBannerActive: activeSnap?.soundOffBannerActive ?? false,
            sessionMode: effectiveMode,
            isMoonlight: false,
            switchableApps: activeState?.apps ?? [],
            quickSettings: savedQuick,
            clipboardSyncEnabled: clipSync,
            swapCommandControl: swapCmd
        )
    }

    private func syncNowPlaying(holdingSoundAlone: Bool, activeId: String?) {
        let title = nowPlayingTitleProvider()
        if holdingSoundAlone, let id = activeId {
            nowPlaying.update(
                state: .playing(title: title),
                onPlay: { [weak self] in
                    Task { @MainActor [weak self] in await self?.setSoundHere(connectionId: id) }
                },
                onPause: { [weak self] in
                    Task { @MainActor [weak self] in
                        await self?.setSoundOff(connectionId: id, keepNowPlayingPaused: true)
                    }
                }
            )
        } else if activeId == nil, let pausedId = pausedSoundConnectionId,
                  let snap = snapshots[pausedId], let state = snap.state,
                  snap.access.screenGranted, snap.access.hostSoundSupported,
                  state.video != .selfDevice, state.audio.on == .none
        {
            nowPlaying.update(
                state: .paused(title: title),
                onPlay: { [weak self] in
                    Task { @MainActor [weak self] in await self?.setSoundHere(connectionId: pausedId) }
                },
                onPause: {}
            )
        } else {
            pausedSoundConnectionId = nil
            nowPlaying.update(state: .inactive, onPlay: {}, onPause: {})
        }
    }

    func closePlayWindowUI() {
        playWindow.isOpen = false
        playWindowOpenConnectionId = nil
        reconcileTelemetryTicker()
        displayWake.setWindowState(visible: false, miniaturized: false)
        onClosePlayWindow?()
    }
}
