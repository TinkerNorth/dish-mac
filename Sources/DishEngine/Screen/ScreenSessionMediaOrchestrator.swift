// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore

/// Owns media-session reconciliation, opening, fatal-decoder/end callbacks, and
/// cross-protocol Satellite/Moonlight session teardown on behalf of `ScreenSessionDriver`.
@MainActor
final class ScreenSessionMediaOrchestrator {

    weak var driver: ScreenSessionDriver?

    func tearDownActiveMediaForConnection(_ id: String) {
        guard let driver else { return }
        driver.multiStream.clearStream(for: id)
        if driver.mediaHost.activeMediaConnectionId == id {
            driver.mediaHost.stopMediaSession(closeSocket: false)
            driver.audioRoute.userLocalSoundMuted = false
            if case .satellite(id) = driver.state.activePlaySession {
                driver.state.activePlaySession = .none
            }
            if driver.sink?.playWindow.isOpen == true, driver.sink?.playWindow.connectionId == id {
                driver.closePlayWindowUI()
            }
        }
        if driver.audioRoute.pausedSoundConnectionId == id {
            driver.audioRoute.pausedSoundConnectionId = nil
        }
    }

    func reconcileMediaSession(state: ScreenStateResponse, for id: String) async {
        guard let driver else { return }
        if reconcileActiveV8Session(state: state, for: id, driver: driver) {
            return
        }
        guard let offer = driver.mediaHost.matchingSelfOffer(state: state) else {
            tearDownIfActiveMedia(for: id)
            return
        }
        if let live = driver.mediaHost.activeSession,
           driver.mediaHost.activeMediaConnectionId == id,
           live.streamId == offer.id
        {
            updateExistingMediaSession(live, offer: offer, for: id)
            return
        }
        await driver.mediaHost.ensureOpenedSession(offer: offer, connectionId: id) { [weak self] streamKey in
            await self?.openNewMediaSession(offer: offer, for: id, streamKey: streamKey)
        }
    }

    func openDirectMediaSession(offer: ScreenStreamOffer, for id: String) async {
        guard let driver else { return }
        guard let target = await driver.restGateway.screenRestTarget(for: id) else {
            driver.multiStream.clearStream(for: id)
            driver.recordLocalEnding(.couldntShowScreen, for: id)
            return
        }
        driver.audioRoute.pausedSoundConnectionId = nil
        driver.audioRoute.userLocalSoundMuted = false
        guard driver.mediaHost.openDirectSession(
            offer: offer,
            connectionId: id,
            target: target,
            callbacks: makeMediaCallbacks(connectionId: id, streamId: offer.id)
        ) != nil else {
            driver.multiStream.clearStream(for: id)
            driver.recordLocalEnding(.couldntShowScreen, for: id)
            return
        }
        driver.hostBridge.handleScreenEvent(.sessionCreated(connectionId: id, streamId: offer.id))
        driver.reconcileTelemetryTicker()
    }

    func stopSatellitePicturePreservingSoundAlone(connectionId id: String) async {
        guard let driver else { return }
        let otherState = driver.sink?.snapshots[id]?.state
        let clearVideo = otherState?.video == .selfDevice
        let keepSoundAlone = otherState?.audio.on == .selfDevice && otherState?.audio.route == .device
        let v8Id = driver.multiStream.removeStream(for: id)?.streamId
        driver.state.activePlaySession = .none
        driver.setActiveDiagnostic(nil)
        if !keepSoundAlone, driver.mediaHost.activeMediaConnectionId == id {
            driver.mediaHost.stopMediaSession(closeSocket: false)
            driver.audioRoute.userLocalSoundMuted = false
        }
        driver.mediaHost.frameMailbox.clear()
        driver.closePlaySurface(for: id)
        if let v8Id {
            _ = await driver.restGateway.deleteScreenStream(for: id, streamId: v8Id, stopApp: false)
            return
        }
        guard clearVideo else { return }
        await driver.sendWrite(connectionId: id, delta: ScreenWriteDelta(video: "none"), openPlayWindowOnSelfVideo: false)
    }

    func releaseResidualSatelliteVideoBeforeMoonlight() {
        guard let driver else { return }
        if case let .satellite(satId) = driver.state.activePlaySession {
            let satState = driver.sink?.snapshots[satId]?.state
            let keepSoundAlone = satState?.audio.on == .selfDevice && satState?.audio.route == .device
            if !keepSoundAlone {
                driver.mediaHost.stopMediaSession(closeSocket: false)
            }
            if satState?.video == .selfDevice {
                Task { @MainActor [weak driver] in
                    await driver?.sendWrite(
                        connectionId: satId,
                        delta: ScreenWriteDelta(video: "none"),
                        openPlayWindowOnSelfVideo: false
                    )
                }
            }
            driver.mediaHost.frameMailbox.clear()
        } else if let satId = driver.mediaHost.activeMediaConnectionId {
            let satState = driver.sink?.snapshots[satId]?.state
            if !(satState?.audio.on == .selfDevice && satState?.audio.route == .device) {
                driver.mediaHost.stopMediaSession(closeSocket: false)
            }
        }
    }

    func stopOtherPcAudioIfNeeded(startingOn newId: String) async {
        guard let driver, let otherId = driver.mediaHost.activeMediaConnectionId, otherId != newId else { return }
        let otherState = driver.sink?.snapshots[otherId]?.state
        let clearVideo = otherState?.video == .selfDevice
        let clearAudio = otherState?.audio.on == .selfDevice && otherState?.audio.route == .device
        driver.mediaHost.stopMediaSession(closeSocket: false)
        if clearVideo {
            if case .satellite(otherId) = driver.state.activePlaySession {
                driver.state.activePlaySession = .none
            }
            driver.closePlaySurface(for: otherId)
        }
        guard clearVideo || clearAudio else { return }
        let delta = ScreenWriteDelta(video: clearVideo ? "none" : nil, audio: clearAudio ? "none" : nil)
        await driver.sendWrite(connectionId: otherId, delta: delta, openPlayWindowOnSelfVideo: false)
    }

    func stopActivePlaySessionIfNeeded(exceptConnectionId newId: String?) async {
        guard let driver else { return }
        switch driver.state.activePlaySession {
        case .none:
            break
        case let .moonlight(context) where context.hostId != newId:
            driver.state.activePlaySession = .none
            driver.reconfigurator.liveSessionQuickSettings = nil
            driver.audioRoute.userLocalSoundMuted = false
            driver.setActiveDiagnostic(nil)
            driver.hostBridge.stopMoonlightStream(hostId: context.hostId)
            driver.mediaHost.frameMailbox.clear()
        case let .satellite(satId) where satId != newId:
            await stopSatellitePicturePreservingSoundAlone(connectionId: satId)
        case .moonlight, .satellite:
            break
        }
    }

    private func reconcileActiveV8Session(
        state: ScreenStateResponse,
        for id: String,
        driver: ScreenSessionDriver
    ) -> Bool {
        guard let v8Id = driver.multiStream.activeV8Streams[id]?.streamId,
              driver.mediaHost.activeMediaConnectionId == id,
              driver.mediaHost.activeSession?.streamId == v8Id else
        {
            return false
        }
        if !state.streams.isEmpty, !state.streams.contains(where: { $0.id == v8Id }) {
            driver.multiStream.clearStream(for: id)
            tearDownIfActiveMedia(for: id)
            return true
        }
        if let offer = driver.mediaHost.matchingSelfOffer(state: state),
           offer.id == v8Id,
           let live = driver.mediaHost.activeSession
        {
            updateExistingMediaSession(live, offer: offer, for: id)
        }
        return true
    }

    private func openNewMediaSession(offer: ScreenStreamOffer, for id: String, streamKey: OpenedStreamKey) async {
        guard let driver,
              let target = await driver.restGateway.screenRestTarget(for: id),
              let latestState = driver.sink?.snapshots[id]?.state,
              let latestOffer = driver.mediaHost.matchingSelfOffer(state: latestState),
              latestOffer.id == offer.id else
        {
            return
        }
        driver.audioRoute.pausedSoundConnectionId = nil
        driver.audioRoute.userLocalSoundMuted = false
        guard driver.mediaHost.finishOpeningSession(
            offer: latestOffer,
            connectionId: id,
            streamKey: streamKey,
            target: target,
            callbacks: makeMediaCallbacks(connectionId: id, streamId: latestOffer.id)
        ) != nil else {
            driver.recordLocalEnding(.couldntShowScreen, for: id)
            return
        }
        driver.hostBridge.handleScreenEvent(.sessionCreated(connectionId: id, streamId: latestOffer.id))
        if latestOffer.video != nil {
            driver.openPlaySurface(for: id)
        }
        driver.reconcileTelemetryTicker()
    }

    private func updateExistingMediaSession(_ live: ScreenMediaSession, offer: ScreenStreamOffer, for id: String) {
        guard let driver else { return }
        let hadVideo = live.hasVideo
        driver.mediaHost.updateExistingSession(live, offer: offer)
        if offer.video != nil {
            if !hadVideo || driver.sink?.playWindow.isOpen != true {
                driver.openPlaySurface(for: id)
            } else {
                driver.state.activePlaySession = .satellite(connectionId: id)
            }
        } else if case .satellite(id) = driver.state.activePlaySession {
            driver.state.activePlaySession = .none
            driver.closePlaySurface(for: id)
        }
        driver.reconcileTelemetryTicker()
    }

    private func makeMediaCallbacks(connectionId id: String, streamId: UInt32) -> ScreenMediaCallbacks {
        ScreenMediaCallbacks(
            onEnded: { [weak self] reason in
                Task { @MainActor [weak self] in
                    await self?.handleMediaSessionEnded(connectionId: id, streamId: streamId, reason: reason)
                }
            },
            onNeedsRestRefresh: { [weak self] in
                Task { @MainActor [weak self] in await self?.driver?.refresh(connectionId: id) }
            },
            onAudioOutputLost: { [weak self] in
                Task { @MainActor [weak self] in
                    guard let driver = self?.driver, driver.mediaHost.activeMediaConnectionId == id else { return }
                    await driver.setSoundOff(
                        connectionId: id,
                        keepNowPlayingPaused: driver.audioRoute.menuBarSound.isHoldingSoundAlone
                    )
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
        guard let driver, driver.mediaHost.activeSession?.streamId == streamId else { return }
        driver.multiStream.clearStreamIfMatching(streamId, for: id)
        driver.mediaHost.stopMediaSession(closeSocket: false)
        driver.audioRoute.userLocalSoundMuted = false
        if reason == .adminStopped {
            driver.surfaceAdminStopped(for: id)
        }
        if reason != .restarted {
            driver.closePlaySurface(for: id)
        }
        await driver.refresh(connectionId: id)
    }

    private func handleFatalMediaDecoderError(connectionId id: String, streamId: UInt32) async {
        guard let driver, driver.mediaHost.activeSession?.streamId == streamId else { return }
        let activeCodec = driver.sink?.snapshots[id]?.state?.stream?.video?.codec
        if activeCodec == .av1 || activeCodec == .hevc {
            driver.mediaHost.stopMediaSession(closeSocket: false)
            driver.state.activePlaySession = .satellite(connectionId: id)
            driver.setActiveDiagnostic(.decoderFallbackFailed(codecName: activeCodec == .av1 ? "AV1" : "HEVC"))
            driver.updatePlayWindowAndMenuBar()
            return
        }
        driver.recordLocalEnding(.couldntShowScreen, for: id)
        await driver.postLegacyStopVideo(keepSoundAlone: true, for: id)
    }

    private func tearDownIfActiveMedia(for id: String) {
        guard let driver, driver.mediaHost.activeMediaConnectionId == id else { return }
        driver.mediaHost.stopMediaSession(closeSocket: false)
        driver.audioRoute.userLocalSoundMuted = false
        driver.closePlaySurface(for: id)
    }
}
