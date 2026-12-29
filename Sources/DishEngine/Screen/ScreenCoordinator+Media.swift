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

    func setAudioStreamPopoverOpen(_ open: Bool) {
        guard audioStreamPopoverOpen != open else { return }
        audioStreamPopoverOpen = open
        reconcileTelemetryTicker()
    }

    func reconcileTelemetryTicker() {
        let hasLiveMedia = activeSession != nil || activeMoonlightContext != nil
        let shouldRun = playWindow.isOpen && hasLiveMedia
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
        userLocalSoundMuted = false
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
        dispatchConnectionTransition(id: id, previous: previous, current: current)
        updatePlayWindowAndMenuBar()
    }

    private func dispatchConnectionTransition(
        id: String,
        previous: ObservedConnectionState?,
        current: ObservedConnectionState
    ) {
        if isNewlyLiveGranted(previous: previous, current: current) {
            Task { @MainActor [weak self] in
                await self?.handleEnteredLiveGranted(connectionId: id)
            }
        } else if isLiveLink(previous?.state), !isLiveLink(current.state) {
            handleLeftLiveSession(connectionId: id)
        } else if !current.screenGranted, previous?.screenGranted == true {
            handleGrantRevoked(connectionId: id)
        } else if current.state == .idle || current.state == .stale, previous?.state == .linking {
            clearPendingTilePress(for: id)
        }
    }

    private func isLiveLink(_ state: SessionState?) -> Bool {
        state == .live || state == .faltering
    }

    private func isNewlyLiveGranted(
        previous: ObservedConnectionState?,
        current: ObservedConnectionState
    ) -> Bool {
        guard current.state == .live, current.screenGranted else { return false }
        return !(previous?.state == .live && previous?.screenGranted == true)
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
        let (wasVideo, wasSoundAlone) = activeMediaOwnership(for: id)
        tearDownActiveMediaForConnection(id)
        if wasVideo {
            recordLocalEnding(.connectionLost, for: id)
        } else if wasSoundAlone {
            deliverSoundEndedToast(.soundConnectionLost)
        }
        clearPendingTilePress(for: id)
    }

    private func activeMediaOwnership(for id: String) -> (video: Bool, soundAlone: Bool) {
        guard activeMediaConnectionId == id else { return (false, false) }
        let video = activeSession?.hasVideo == true && snapshots[id]?.state?.video == .selfDevice
        let soundAlone = !video && snapshots[id]?.state?.audio.on == .selfDevice
        return (video, soundAlone)
    }

    private func tearDownActiveMediaForConnection(_ id: String) {
        activeV8StreamIds.removeValue(forKey: id)
        activeV8StreamDetails.removeValue(forKey: id)
        activeV8AudioRoutes.removeValue(forKey: id)
        if activeMediaConnectionId == id {
            stopMediaSession(closeSocket: false)
            if case .satellite(id) = activePlaySession {
                activePlaySession = .none
            }
            if playWindow.isOpen, playWindow.connectionId == id {
                closePlayWindowUI()
            }
        }
        if pausedSoundConnectionId == id {
            pausedSoundConnectionId = nil
        }
    }

    private func handleGrantRevoked(connectionId id: String) {
        tearDownActiveMediaForConnection(id)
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
        // MS-MAC-02: Guest `GET /api/screen` returns `video: "other"` and `stream: nil`;
        // keep our active Protocol 8 stream alive unless explicitly absent from a non-empty roster!
        if let v8Id = activeV8StreamIds[id], activeMediaConnectionId == id, activeSession?.streamId == v8Id {
            if !state.streams.isEmpty, !state.streams.contains(where: { $0.id == v8Id }) {
                activeV8StreamIds.removeValue(forKey: id)
                activeV8StreamDetails.removeValue(forKey: id)
                tearDownIfActiveMedia(for: id)
                return
            }
            if let offer = matchingSelfOffer(state: state), offer.id == v8Id, let live = activeSession {
                updateExistingMediaSession(live, offer: offer, state: state, for: id)
            }
            return
        }
        guard let offer = matchingSelfOffer(state: state) else {
            tearDownIfActiveMedia(for: id)
            return
        }
        if let live = activeSession, activeMediaConnectionId == id, live.streamId == offer.id {
            updateExistingMediaSession(live, offer: offer, state: state, for: id)
            return
        }
        await ensureOpenedMediaSession(offer: offer, for: id)
    }

    /// Direct UDP session startup from Protocol 8 `POST /api/screen/streams` HTTP 201 (`MS-MAC-01`).
    func openDirectMediaSession(offer: ScreenStreamOffer, for id: String) async {
        let streamKey = OpenedStreamKey(connectionId: id, streamId: offer.id)
        guard !derivedStreamKeys.contains(streamKey),
              let target = await wifi.screenRestTarget(for: id),
              let viewer = ensureViewer() else { return }
        openedStreamKeys.insert(streamKey)
        derivedStreamKeys.insert(streamKey)
        pausedSoundConnectionId = nil
        stopMediaSession(closeSocket: false)
        guard let session = ScreenMediaSession(
            offer: offer,
            hostAddress: target.ip,
            pairingKeyData: target.pairingKeyData,
            viewerSalt: viewer.salt,
            socket: viewer.socket,
            frameMailbox: frameMailbox,
            audioPlayerFactory: audioPlayerFactory,
            callbacks: makeMediaCallbacks(connectionId: id, streamId: offer.id)
        ) else {
            activeV8StreamIds.removeValue(forKey: id)
            recordLocalEnding(.couldntShowScreen, for: id)
            return
        }
        let state = snapshots[id]?.state ?? ScreenStateResponse()
        activateOpenedMediaSession(session, offer: offer, state: state, for: id)
    }

    private func matchingSelfOffer(state: ScreenStateResponse) -> ScreenStreamOffer? {
        guard let offer = state.stream,
              ScreenDecisions.offerMatchesViewer(offer, viewerTagHex: viewerTagHex),
              state.video == .selfDevice || state.audio.on == .selfDevice else
        {
            return nil
        }
        return offer
    }

    private func tearDownIfActiveMedia(for id: String) {
        guard activeMediaConnectionId == id else { return }
        stopMediaSession(closeSocket: false)
        if playWindow.isOpen, playWindow.connectionId == id {
            closePlayWindowUI()
        }
    }

    private func ensureOpenedMediaSession(offer: ScreenStreamOffer, for id: String) async {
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

    private func updateExistingMediaSession(
        _ live: ScreenMediaSession,
        offer: ScreenStreamOffer,
        state: ScreenStateResponse,
        for id: String
    ) {
        let hadVideo = live.hasVideo
        live.updateTracks(
            video: offer.video,
            audioEnabled: offer.audio != nil,
            audioChannels: offer.audio?.channels ?? ScreenMediaConstants.audioChannels,
            captureStrategy: offer.captureStrategy
        )
        displayWake.setReceivingPicture(offer.video != nil)
        if offer.video != nil {
            if case let .moonlight(moon) = activePlaySession {
                onMoonlightStopRequested?(moon.hostId)
            }
            activePlaySession = .satellite(connectionId: id)
            if !hadVideo || !playWindow.isOpen {
                resetDiagnosticsForNewStream()
                playWindow.isOpen = true
                playWindowOpenConnectionId = id
                if state.audio.route == .off {
                    armSoundOffBanner(for: id)
                }
                onOpenPlayWindow?()
            }
        } else if offer.video == nil, case .satellite(id) = activePlaySession {
            activePlaySession = .none
            if playWindow.isOpen, playWindow.connectionId == id {
                closePlayWindowUI()
            }
        }
        reconcileTelemetryTicker()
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
        activateOpenedMediaSession(session, offer: latestOffer, state: latestState, for: id)
    }

    private func activateOpenedMediaSession(
        _ session: ScreenMediaSession,
        offer: ScreenStreamOffer,
        state: ScreenStateResponse,
        for id: String
    ) {
        activeSession = session
        activeMediaConnectionId = id
        onSessionCreated?(id, offer.id)
        displayWake.setReceivingPicture(offer.video != nil)
        session.startAsync()
        if offer.video != nil {
            if case let .moonlight(moon) = activePlaySession {
                onMoonlightStopRequested?(moon.hostId)
            }
            activePlaySession = .satellite(connectionId: id)
            resetDiagnosticsForNewStream()
            if !playWindow.isOpen {
                playWindow.isOpen = true
                playWindowOpenConnectionId = id
                if state.audio.route == .off {
                    armSoundOffBanner(for: id)
                }
                onOpenPlayWindow?()
            }
        }
        reconcileTelemetryTicker()
    }

    private func makeMediaCallbacks(connectionId id: String, streamId: UInt32) -> ScreenMediaCallbacks {
        ScreenMediaCallbacks(
            onEnded: { [weak self] reason in
                Task { @MainActor [weak self] in
                    await self?.handleMediaSessionEnded(connectionId: id, streamId: streamId, reason: reason)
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
                    await self?.handleFatalMediaDecoderError(connectionId: id, streamId: streamId)
                }
            }
        )
    }

    private func handleMediaSessionEnded(connectionId id: String, streamId: UInt32, reason: ScreenEndReason) async {
        guard activeSession?.streamId == streamId else { return }
        if activeV8StreamIds[id] == streamId {
            activeV8StreamIds.removeValue(forKey: id)
            activeV8StreamDetails.removeValue(forKey: id)
        }
        stopMediaSession(closeSocket: false)
        if reason == .adminStopped {
            activePlaySession = .none
            recordLocalEnding(.stoppedByAdmin, for: id)
        }
        if reason != .restarted, playWindow.isOpen, playWindow.connectionId == id {
            closePlayWindowUI()
        }
        await refresh(connectionId: id)
    }

    private func handleFatalMediaDecoderError(connectionId id: String, streamId: UInt32) async {
        guard activeSession?.streamId == streamId else { return }
        let activeCodec = snapshots[id]?.state?.stream?.video?.codec
        if activeCodec == .av1 || activeCodec == .hevc {
            stopMediaSession(closeSocket: false)
            activePlaySession = .satellite(connectionId: id)
            let codecName = activeCodec == .av1 ? "AV1" : "HEVC"
            setActiveDiagnostic(.decoderFallbackFailed(codecName: codecName))
            updatePlayWindowAndMenuBar()
            return
        }
        recordLocalEnding(.couldntShowScreen, for: id)
        await stopPicture(connectionId: id, alsoStopSoundHere: false)
    }
}
