// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import Foundation

/// Satellite live audio stream state surfaced inside the Play Command Overlay Audio stream popover.
package struct PlayAudioStreamFacts: Equatable, Sendable {
    package var receivingSound: Bool
    package var locallyMuted: Bool
    package var channels: Int
    package var capturedChannels: Int?
    package var isPcm16: Bool
    package var bitrateKbps: Int?
    package var activeStrategy: ScreenSoundStrategy?
    package var strategyLockedByHost: Bool
    package var hostPeriodMs: Double?
    package var castTargetName: String?
    package var outputDeviceName: String
    package var outputDeviceMaxChannels: Int
    package var localBufferFrames: Int
    package var supportsDualAudioRoute: Bool
    package var audioRouteV8: MultiStreamAudioRoute
    package var hasSavedAudioOverride: Bool

    package init(
        receivingSound: Bool = false,
        locallyMuted: Bool = false,
        channels: Int = ScreenMediaConstants.audioChannels,
        capturedChannels: Int? = nil,
        isPcm16: Bool = false,
        bitrateKbps: Int? = nil,
        activeStrategy: ScreenSoundStrategy? = nil,
        strategyLockedByHost: Bool = false,
        hostPeriodMs: Double? = nil,
        castTargetName: String? = nil,
        outputDeviceName: String = "",
        outputDeviceMaxChannels: Int = ScreenMediaConstants.audioChannels,
        localBufferFrames: Int = ScreenMediaConstants.audioFrameSamples,
        supportsDualAudioRoute: Bool = false,
        audioRouteV8: MultiStreamAudioRoute = .withStream,
        hasSavedAudioOverride: Bool = false
    ) {
        self.receivingSound = receivingSound
        self.locallyMuted = locallyMuted
        self.channels = channels
        self.capturedChannels = capturedChannels
        self.isPcm16 = isPcm16
        self.bitrateKbps = bitrateKbps
        self.activeStrategy = activeStrategy
        self.strategyLockedByHost = strategyLockedByHost
        self.hostPeriodMs = hostPeriodMs
        self.castTargetName = castTargetName
        self.outputDeviceName = outputDeviceName
        self.outputDeviceMaxChannels = outputDeviceMaxChannels
        self.localBufferFrames = localBufferFrames
        self.supportsDualAudioRoute = supportsDualAudioRoute
        self.audioRouteV8 = audioRouteV8
        self.hasSavedAudioOverride = hasSavedAudioOverride
    }
}

/// Play window structural projection, isolated 2 Hz telemetry refresh,
/// congestion edge sync, and Now Playing coordination.
extension ScreenCoordinator {

    func updatePlayWindowAndMenuBar() {
        let activeId = activeMediaConnectionId
        let activeSnap = activeId.flatMap { snapshots[$0] }
        let activeState = activeSnap?.state
        let conn = activeId.flatMap { wifi.connections[$0] }
        let pcName: String = if let server = conn?.server {
            server.name.isEmpty ? server.ip : server.name
        } else {
            ""
        }

        let hasV8SelfStream = activeId.flatMap { activeV8StreamIds[$0] } != nil
        let holdingSatelliteVideo = activeId != nil
            && (activeState?.video == .selfDevice || hasV8SelfStream)
            && activeSession?.hasVideo == true
        let isSatellitePlayActive: Bool = if case let .satellite(satId) = activePlaySession, satId == activeId {
            holdingSatelliteVideo
        } else {
            false
        }
        let holdingSoundAlone = activeState?.audio.on == .selfDevice && !isSatellitePlayActive

        let nextMenuBar = MenuBarSoundFacts(
            connectionId: holdingSoundAlone ? activeId : nil,
            pcName: holdingSoundAlone ? pcName : nil,
            isHoldingSoundAlone: holdingSoundAlone
        )
        if menuBarSound != nextMenuBar {
            menuBarSound = nextMenuBar
        }

        projectActivePlaySession(
            activeId: activeId,
            activeSnap: activeSnap,
            activeState: activeState,
            conn: conn,
            pcName: pcName,
            holdingSatelliteVideo: holdingSatelliteVideo
        )
        reconcileTelemetryTicker()
        syncNowPlaying(holdingSoundAlone: holdingSoundAlone, activeId: activeId)
    }

    private func projectActivePlaySession(
        activeId: String?,
        activeSnap: PcScreenSnapshot?,
        activeState: ScreenStateResponse?,
        conn: WifiConnection?,
        pcName: String,
        holdingSatelliteVideo: Bool
    ) {
        switch activePlaySession {
        case let .moonlight(context):
            projectMoonlightPlayWindow(context)
        case let .satellite(satId):
            let satSnap = snapshots[satId]
            let satState = satSnap?.state
            let satConn = wifi.connections[satId]
            let satName = satConn.map { $0.server.name.isEmpty ? $0.server.ip : $0.server.name } ?? pcName
            let telemetry = currentTelemetrySnapshot(activeSnap: satSnap, activeState: satState)
            if playTelemetry != telemetry {
                playTelemetry = telemetry
            }
            let keepForDecoderRecovery = if case .decoderFallbackFailed = activeDiagnostic {
                true
            } else {
                false
            }
            let holdingHere = (satId == activeId && holdingSatelliteVideo) || keepForDecoderRecovery
            if !holdingHere {
                activePlaySession = .none
            }
            let nextWindow = buildPlayWindowFacts(
                activeId: satId,
                activeSnap: satSnap,
                activeState: satState,
                conn: satConn,
                pcName: satName,
                holdingVideoHere: holdingHere,
                telemetry: telemetry
            )
            applyProjectedPlayWindow(nextWindow)
        case .none:
            let telemetry = currentTelemetrySnapshot(activeSnap: activeSnap, activeState: activeState)
            if playTelemetry != telemetry {
                playTelemetry = telemetry
            }
            let closed = PlayWindowFacts(isOpen: false, displayMetrics: displayMetricsProvider())
            applyProjectedPlayWindow(closed)
        }
    }

    private func projectMoonlightPlayWindow(_ context: MoonlightPlayContext) {
        var next = playWindow
        next.isOpen = true
        next.isMoonlight = true
        next.connectionId = context.hostId
        next.pcName = context.pcName
        next.appId = context.appId
        next.appName = context.appName
        next.isDesktop = context.isDesktop
        next.switchableApps = context.switchableApps
        next.quickSettings = liveSessionQuickSettings ?? context.quickSettings
        next.liveReconfigureState = liveReconfigureState
        next.liveReconfigureHelperNote = liveReconfigureHelperNote
        next.hostCapabilities = hostCapabilityGateProvider(context.hostId)
        next.displayMetrics = displayMetricsProvider()
        next.clipboardSyncEnabled = wifi.store.clipboardSyncEnabled(for: context.hostId)
        next.swapCommandControl = wifi.store.swapCommandControl(for: context.hostId)
        next.audioRoute = userLocalSoundMuted ? .off : .picture
        next.audioOn = userLocalSoundMuted ? .none : .selfDevice
        next.audioStream.receivingSound = true
        next.audioStream.locallyMuted = userLocalSoundMuted
        let outputInfo = ScreenAudioOutputUnit.currentOutputDeviceInfo()
        next.audioStream.outputDeviceName = outputInfo.name
        next.audioStream.outputDeviceMaxChannels = outputInfo.maxChannels
        next.audioStream.localBufferFrames = outputInfo.bufferFrames
        next.audioStream.channels = context.quickSettings.soundFormat.requestedChannels(
            outputMaxChannels: outputInfo.maxChannels
        )
        next.audioStream.hasSavedAudioOverride = hasPersistedAudioOverride(
            connectionId: context.hostId,
            appId: context.isDesktop ? nil : context.appId
        )
        next.activeDiagnostic = activeDiagnostic
        applyProjectedPlayWindow(next)
    }

    private func applyProjectedPlayWindow(_ nextWindow: PlayWindowFacts) {
        if playWindow != nextWindow {
            playWindow = nextWindow
        }
        let nextOpenId = nextWindow.isOpen ? nextWindow.connectionId : nil
        if playWindowOpenConnectionId != nextOpenId {
            playWindowOpenConnectionId = nextOpenId
        }
    }

    func refreshPlayTelemetrySnapshot(now: Date = Date()) {
        if case let .moonlight(moon) = activePlaySession {
            if let (summary, perStage) = moonlightTelemetryProvider?(moon.hostId) {
                if playTelemetry != summary {
                    playTelemetry = summary
                }
                if playPerStageTelemetry != perStage {
                    playPerStageTelemetry = perStage
                }
                syncPlayWindowCongestionEdge(summary, now: now)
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
        syncPlayWindowCongestionEdge(next, now: now)
    }

    /// Evaluates sustained 5 s congestion hysteresis & 4 s UDP blocked diagnostics
    /// without churning the structural `playWindow` slice on benign 2 Hz ticks.
    private func syncPlayWindowCongestionEdge(_ telemetry: ScreenMediaTelemetry, now: Date) {
        evaluateLiveDiagnostics(telemetry: telemetry, now: now)
        let wasCongested = playWindow.telemetry.lossPercent > Self.congestionTriggerLossPercent
        let isCongested = activeDiagnostic == .congestion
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
        let closingName = activeSnap?.closingAppId.flatMap { cid in activeState?.apps.first(where: { $0.id == cid })?.name }
        let isDesktop = (appRecord?.kind ?? .desktop) == .desktop
        let effectiveMode = activeId.flatMap { sessionModeOverrides[$0] } ?? activeState?.sessionMode ?? (isDesktop ? .desktop : .game)
        let activeQuick = liveSessionQuickSettings
            ?? activeId.map { resolvedStreamSettings(connectionId: $0, appId: currentApp?.id) }
            ?? StreamQuickSettings()
        var facts = PlayWindowFacts(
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
            hostCapabilities: activeId.map { hostCapabilityGateProvider($0) } ?? .unrestricted,
            displayMetrics: displayMetricsProvider(),
            clipboardSyncEnabled: activeId.map { wifi.store.clipboardSyncEnabled(for: $0) } ?? false,
            swapCommandControl: activeId.map { wifi.store.swapCommandControl(for: $0) } ?? false,
            audioStream: buildAudioStreamFacts(activeSnap: activeSnap, activeState: activeState, telemetry: telemetry),
            activeDiagnostic: activeDiagnostic
        )
        applyMultiStreamPlayWindowFacts(&facts, activeId: activeId, activeState: activeState)
        return facts
    }

    private func applyMultiStreamPlayWindowFacts(
        _ facts: inout PlayWindowFacts,
        activeId: String?,
        activeState: ScreenStateResponse?
    ) {
        let v8Id = activeId.flatMap { activeV8StreamIds[$0] }
        let selfStream = activeState?.streams.first(where: { $0.isSelf || (v8Id != nil && $0.id == v8Id) })
            ?? activeId.flatMap { activeV8StreamDetails[$0] }
        facts.streamId = v8Id ?? selfStream?.id ?? activeState?.stream?.id
        facts.inputControlMode = selfStream?.inputMode
        facts.playerSlot = selfStream?.playerSlot
        facts.activeDisplayId = selfStream?.displayId
        facts.displays = activeState?.displays ?? []
        facts.streams = activeState?.streams ?? []
        facts.roster = activeState?.roster ?? []
        facts.panicMuteActive = activeState?.multiStream?.panicMuteActive ?? false
        facts.multiStreamInfoBanner = multiStreamInfoBanner ?? selfStream?.degradationReason
        facts.callerRole = activeState?.multiStream?.callerRole ?? .guest
        facts.isMultiStreamEnabled = activeState?.multiStream?.enabled == true
        let meta = activeState?.multiStream
        facts.activeViewerCount = max(
            1,
            meta?.activeViewerCount ?? 0,
            meta?.activeStreamCount ?? 0,
            activeState?.streams.count ?? 0
        )
        facts.multiStreamConflict = multiStreamConflictNotice
    }

    private func buildAudioStreamFacts(
        activeSnap: PcScreenSnapshot?,
        activeState: ScreenStateResponse?,
        telemetry: ScreenMediaTelemetry
    ) -> PlayAudioStreamFacts {
        let stream = activeState?.stream
        let pipeline = activeSnap?.access.hostPipeline
        let activeId = activeSnap?.connectionId
        let receiving = (activeState?.audio.on == .selfDevice || (activeId.flatMap { activeV8StreamIds[$0] } != nil))
            && (stream?.audio != nil || telemetry.audioHealth.isPlaying)
        let configured = pipeline?.soundStrategyConfigured
        let lockedByHost = (stream?.audio?.soundStrategyLocked ?? false) || (configured != nil && configured != .auto)
        let activeStrategy = stream?.audio?.soundStrategy
            ?? stream?.telemetry?.soundStrategyActive
            ?? pipeline?.soundStrategyActive
        let castName: String? = if case let .cast(_, name, _) = activeState?.video, !name.isEmpty {
            name
        } else {
            nil
        }
        let outputInfo = ScreenAudioOutputUnit.currentOutputDeviceInfo()
        let v8Route = activeId.flatMap { activeV8AudioRoutes[$0] }
            ?? (activeState?.audio.route == .off ? .off : .withStream)
        let deliveredChannels = stream?.audio?.channels
            ?? activeId.flatMap { activeV8AudioChannels[$0] }
            ?? telemetry.audioHealth.channels
        let capturedChannels = stream?.audio?.capturedChannels
            ?? activeId.flatMap { activeV8CapturedChannels[$0] }
        let savedAudio = activeId.map {
            hasPersistedAudioOverride(connectionId: $0, appId: activeState?.app?.id)
        } ?? false
        return PlayAudioStreamFacts(
            receivingSound: receiving,
            locallyMuted: userLocalSoundMuted,
            channels: deliveredChannels,
            capturedChannels: capturedChannels,
            isPcm16: telemetry.audioHealth.isPcm16,
            bitrateKbps: stream?.audio?.bitrateKbps,
            activeStrategy: activeStrategy,
            strategyLockedByHost: lockedByHost,
            hostPeriodMs: pipeline?.soundPeriodMs,
            castTargetName: castName,
            outputDeviceName: outputInfo.name,
            outputDeviceMaxChannels: outputInfo.maxChannels,
            localBufferFrames: outputInfo.bufferFrames,
            supportsDualAudioRoute: activeState?.multiStream?.enabled == true,
            audioRouteV8: v8Route,
            hasSavedAudioOverride: savedAudio
        )
    }

    private func hasPersistedAudioOverride(connectionId id: String, appId: String?) -> Bool {
        if wifi.store.pcStreamOverride(for: id).hasAudioOverride {
            return true
        }
        if let appId, wifi.store.appStreamOverride(for: id, appId: appId).hasAudioOverride {
            return true
        }
        return false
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
        switch activePlaySession {
        case let .moonlight(context):
            onMoonlightLocalMuteChanged?(context.hostId, muted)
        case .satellite, .none:
            activeSession?.setLocalAudioMuted(muted)
        }
        updatePlayWindowAndMenuBar()
    }
}
