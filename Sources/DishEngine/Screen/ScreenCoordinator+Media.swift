// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.
//
// Media session reconciliation, Play window / menu-bar fact synthesis, and
// Now Playing synchronization for `ScreenCoordinator`.

import DishCore
import Foundation

extension ScreenCoordinator {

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
            live.setAudioActive(offer.audio != nil, audioFactory: audioPlayerFactory)
            displayWake.setReceivingPicture(offer.video != nil)
            if offer.video == nil, playWindow.isOpen, playWindow.connectionId == id {
                closePlayWindowUI()
            }
            return
        }

        guard !openedStreamIds.contains(offer.id) else { return }
        await openNewMediaSession(offer: offer, for: id)
    }

    private func openNewMediaSession(offer: ScreenStreamOffer, for id: String) async {
        guard let target = await wifi.screenRestTarget(for: id),
              let viewer = ensureViewer() else { return }
        stopMediaSession(closeSocket: false)
        guard let session = ScreenMediaSession(
            offer: offer,
            hostAddress: target.ip,
            pairingKeyData: target.pairingKeyData,
            viewerSalt: viewer.salt,
            socket: viewer.socket,
            frameMailbox: frameMailbox,
            audioPlayer: offer.audio != nil ? audioPlayerFactory() : nil,
            callbacks: makeMediaCallbacks(connectionId: id, streamId: offer.id)
        ) else {
            recordLocalEnding(.couldntShowScreen, for: id)
            return
        }
        openedStreamIds.insert(offer.id)
        activeSession = session
        activeMediaConnectionId = id
        displayWake.setReceivingPicture(offer.video != nil)
        session.start()
        if offer.video != nil, !playWindow.isOpen {
            playWindow.isOpen = true
            playWindowOpenConnectionId = id
            onOpenPlayWindow?()
        }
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
            onFrameChanged: { [weak self] in
                Task { @MainActor [weak self] in
                    self?.displayWake.noteFrameChanged()
                }
            },
            onAudioOutputLost: { [weak self] in
                Task { @MainActor [weak self] in
                    guard let self, activeMediaConnectionId == id else { return }
                    await setSoundOff(connectionId: id, keepNowPlayingPaused: false)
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
        let telemetry = activeSession?.telemetrySnapshot() ?? ScreenMediaTelemetry()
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
        syncNowPlaying(holdingSoundAlone: holdingSoundAlone, activeId: activeId)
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
        return PlayWindowFacts(
            isOpen: playWindow.isOpen && holdingVideoHere,
            connectionId: holdingVideoHere ? activeId : nil,
            pcName: pcName,
            appId: currentApp?.id,
            appName: appRecord?.name ?? "",
            isDesktop: (appRecord?.kind ?? .desktop) == .desktop,
            isStarting: currentApp?.state == .starting,
            isStoppedResponding: telemetry.isStalled || conn?.state == .faltering,
            isCaptureBlocked: telemetry.isCaptureBlocked,
            hasFirstPicture: telemetry.hasFirstPicture,
            closingAppName: closingName,
            stillRunningAppName: activeSnap?.stillRunningAppName,
            audioRoute: activeState?.audio.route,
            audioOn: activeState?.audio.on ?? .none,
            hostSoundSupported: activeSnap?.access.hostSoundSupported ?? true,
            couldntPlaySound: activeSnap?.couldntPlaySound ?? false,
            telemetry: telemetry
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
        } else if let pausedId = pausedSoundConnectionId,
                  let state = snapshots[pausedId]?.state,
                  state.video != .none,
                  state.video != .selfDevice,
                  state.audio.route == .off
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
        displayWake.setWindowState(visible: false, miniaturized: false)
        onClosePlayWindow?()
    }
}
