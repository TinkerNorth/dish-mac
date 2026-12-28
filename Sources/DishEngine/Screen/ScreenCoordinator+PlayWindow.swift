// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import Foundation

/// Satellite live audio stream state surfaced inside the Play Command Overlay Audio stream popover.
package struct PlayAudioStreamFacts: Equatable, Sendable {
    package var receivingSound: Bool
    package var locallyMuted: Bool
    package var channels: Int
    package var bitrateKbps: Int?
    package var activeStrategy: ScreenSoundStrategy?
    package var strategyLockedByHost: Bool
    package var hostPeriodMs: Double?
    package var castTargetName: String?

    package init(
        receivingSound: Bool = false,
        locallyMuted: Bool = false,
        channels: Int = ScreenMediaConstants.audioChannels,
        bitrateKbps: Int? = nil,
        activeStrategy: ScreenSoundStrategy? = nil,
        strategyLockedByHost: Bool = false,
        hostPeriodMs: Double? = nil,
        castTargetName: String? = nil
    ) {
        self.receivingSound = receivingSound
        self.locallyMuted = locallyMuted
        self.channels = channels
        self.bitrateKbps = bitrateKbps
        self.activeStrategy = activeStrategy
        self.strategyLockedByHost = strategyLockedByHost
        self.hostPeriodMs = hostPeriodMs
        self.castTargetName = castTargetName
    }
}

/// Play window structural projection, isolated 2 Hz telemetry refresh,
/// congestion edge sync, and Now Playing coordination.
extension ScreenCoordinator {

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
            syncPlayWindowCongestionEdge(summary)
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
        syncPlayWindowCongestionEdge(next)
    }

    /// Propagates congestion state transitions (`lossPercent > 5.0`) into `playWindow.telemetry`
    /// without churning the structural `playWindow` slice on every benign 2 Hz telemetry tick.
    private func syncPlayWindowCongestionEdge(_ telemetry: ScreenMediaTelemetry) {
        let wasCongested = playWindow.telemetry.lossPercent > 5.0
        let isCongested = telemetry.lossPercent > 5.0
        if wasCongested != isCongested {
            playWindow.telemetry = telemetry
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
        let resolvedQuick = activeId.map { resolvedStreamSettings(connectionId: $0, appId: currentApp?.id) } ?? StreamQuickSettings()
        let activeQuick = liveSessionQuickSettings ?? resolvedQuick
        let capabilities = activeId.map { hostCapabilityGateProvider($0) } ?? .unrestricted
        let clipSync = activeId.map { wifi.store.clipboardSyncEnabled(for: $0) } ?? false
        let swapCmd = activeId.map { wifi.store.swapCommandControl(for: $0) } ?? false
        let audioFacts = buildAudioStreamFacts(activeSnap: activeSnap, activeState: activeState, telemetry: telemetry)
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
            telemetry: telemetry,
            sessionMode: effectiveMode,
            isMoonlight: false,
            switchableApps: activeState?.apps ?? [],
            quickSettings: activeQuick,
            liveReconfigureState: liveReconfigureState,
            liveReconfigureHelperNote: liveReconfigureHelperNote,
            hostCapabilities: capabilities,
            displayMetrics: displayMetricsProvider(),
            clipboardSyncEnabled: clipSync,
            swapCommandControl: swapCmd,
            audioStream: audioFacts
        )
    }

    private func buildAudioStreamFacts(
        activeSnap: PcScreenSnapshot?,
        activeState: ScreenStateResponse?,
        telemetry: ScreenMediaTelemetry
    ) -> PlayAudioStreamFacts {
        let stream = activeState?.stream
        let pipeline = activeSnap?.access.hostPipeline
        let receiving = activeState?.audio.on == .selfDevice && stream?.audio != nil
        let configured = pipeline?.soundStrategyConfigured
        let lockedByHost = configured != nil && configured != .auto
        let activeStrategy = stream?.audio?.soundStrategy
            ?? stream?.telemetry?.soundStrategyActive
            ?? pipeline?.soundStrategyActive
        let castName: String? = if case let .cast(_, name, _) = activeState?.video, !name.isEmpty {
            name
        } else {
            nil
        }
        return PlayAudioStreamFacts(
            receivingSound: receiving,
            locallyMuted: userLocalSoundMuted,
            channels: stream?.audio?.channels ?? telemetry.audioHealth.channels,
            bitrateKbps: stream?.audio?.bitrateKbps,
            activeStrategy: activeStrategy,
            strategyLockedByHost: lockedByHost,
            hostPeriodMs: pipeline?.soundPeriodMs,
            castTargetName: castName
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

    func recordLocalEnding(_ ending: LocalPictureEnding, for id: String) {
        localEndingTimers[id] = Date()
        var snap = snapshots[id] ?? PcScreenSnapshot(connectionId: id)
        snap.localEnding = ending
        snapshots[id] = snap
    }

    func clearLocalEnding(for id: String) {
        localEndingTimers.removeValue(forKey: id)
        snapshots[id]?.localEnding = nil
    }

    func updatePendingTileState(connectionId id: String, appId: String?) {
        var snap = snapshots[id] ?? PcScreenSnapshot(connectionId: id)
        snap.pendingTileAppId = appId
        snapshots[id] = snap
    }

    /// Mute or unmute local CoreAudio playback on this Mac without changing PC sound routing.
    package func setLocalSoundMuted(_ muted: Bool) {
        guard userLocalSoundMuted != muted else { return }
        userLocalSoundMuted = muted
        activeSession?.setLocalAudioMuted(muted)
        updatePlayWindowAndMenuBar()
    }
}
