// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.
//
// Thin 1-file `@MainActor` `@Observable` facade composing `ScreenSessionDriver`
// and its 7 focused collaborators (0 mutable post-init closures, `private(set)` UI facts).

import DishCore
import DishKernel
import Foundation
import Observation

/// Control-plane facade for Protocol 6/7/8 screen, sound, Cast, and Moonlight handoff.
@MainActor
@Observable
package final class ScreenCoordinator: ScreenCoordinatorStateSink {

    package internal(set) var snapshots: [String: PcScreenSnapshot] = [:]
    package internal(set) var rememberedGrants: [String: RememberedScreenGrant] = [:]
    package internal(set) var sessionVisiblePlayIds: Set<String> = []
    package private(set) var playWindowOpenConnectionId: String?
    package private(set) var playWindow = PlayWindowFacts()
    package private(set) var playTelemetry = ScreenMediaTelemetry()
    package private(set) var playPerStageTelemetry = ScreenTelemetrySnapshot()
    package private(set) var activeMultiStreamJoinPrompt: MultiStreamJoinPrompt?
    package private(set) var multiStreamConflictNotice: MultiStreamConflictNotice?
    package private(set) var activeDiagnostic: StreamActiveDiagnostic?
    package private(set) var menuBarSound = MenuBarSoundFacts()
    package private(set) var pendingSoundEndedToast: SoundEndedMessage?

    @ObservationIgnored package let restGateway: any ScreenRestGateway
    @ObservationIgnored package let hostBridge: any ScreenHostBridge
    @ObservationIgnored let driver: ScreenSessionDriver

    init(
        wifi: WifiConnectionManager,
        restGateway: (any ScreenRestGateway)? = nil,
        grants: (any ScreenGrantRepository)? = nil,
        hostBridge: (any ScreenHostBridge)? = nil,
        displayWake: ScreenDisplayWakeController = ScreenDisplayWakeController(),
        nowPlaying: any ScreenNowPlayingGateway = NoopScreenNowPlayingGateway(),
        audioOutputInfo: any AudioOutputInfoProviding = CoreAudioOutputInfoProvider(),
        clock: any ClockPort = SystemClock(),
        ticker: any MainActorTicker = TimerTicker(),
        audioPlayerFactory: (@Sendable (Int) -> ScreenAudioPlayer)? = nil
    ) {
        let resolvedGateway = restGateway ?? WifiScreenRestGateway(wifi: wifi)
        let resolvedBridge = hostBridge ?? ClosureScreenHostBridge()
        self.restGateway = resolvedGateway
        self.hostBridge = resolvedBridge
        driver = ScreenSessionDriver(
            wifi: wifi,
            restGateway: resolvedGateway,
            grants: grants ?? wifi.store,
            hostBridge: resolvedBridge,
            displayWake: displayWake,
            nowPlaying: nowPlaying,
            audioOutputInfo: audioOutputInfo,
            clock: clock,
            ticker: ticker,
            audioPlayerFactory: audioPlayerFactory
        )
        driver.sink = self
    }

    // MARK: - Encapsulated read accessors

    package var frameMailbox: ScreenFrameMailbox { driver.mediaHost.frameMailbox }
    package var heldViewerTagHex: String? { driver.mediaHost.heldViewerTagHex }
    package var hasActiveScreenToFlushOnQuit: Bool { driver.hasActiveScreenToFlushOnQuit }
    var activeSession: ScreenMediaSession? { driver.mediaHost.activeSession }
    var activeMediaConnectionId: String? { driver.mediaHost.activeMediaConnectionId }
    var audioPlayerFactory: (@Sendable (Int) -> ScreenAudioPlayer)? { driver.mediaHost.audioPlayerFactory }
    var activeV8Streams: [String: ActiveV8StreamState] { driver.multiStream.activeV8Streams }
    var sessionModeOverrides: [String: ScreenSessionMode] { driver.reconfigurator.sessionModeOverrides }
    var activePlaySession: ActivePlaySession {
        get { driver.state.activePlaySession }
        set { driver.state.activePlaySession = newValue }
    }

    // MARK: - State sink conformance

    func applyProjectedPlayWindow(_ nextWindow: PlayWindowFacts) {
        if playWindow != nextWindow {
            playWindow = nextWindow
        }
        let nextOpenId = nextWindow.isOpen ? nextWindow.connectionId : nil
        if playWindowOpenConnectionId != nextOpenId {
            playWindowOpenConnectionId = nextOpenId
        }
    }

    func mutatePlayWindow(_ mutate: (inout PlayWindowFacts) -> Void) {
        var next = playWindow
        mutate(&next)
        applyProjectedPlayWindow(next)
    }

    func publishTelemetry(summary: ScreenMediaTelemetry, perStage: ScreenTelemetrySnapshot?) {
        if playTelemetry != summary {
            playTelemetry = summary
        }
        if let perStage, playPerStageTelemetry != perStage {
            playPerStageTelemetry = perStage
        }
    }

    func publishActiveDiagnostic(_ diagnostic: StreamActiveDiagnostic?) {
        guard activeDiagnostic != diagnostic else { return }
        activeDiagnostic = diagnostic
        if playWindow.activeDiagnostic != diagnostic {
            mutatePlayWindow { $0.activeDiagnostic = diagnostic }
        }
    }

    func publishAudioAndPrompts(
        menuBarSound nextMenuBar: MenuBarSoundFacts,
        pendingSoundEndedToast nextToast: SoundEndedMessage?,
        joinPrompt nextPrompt: MultiStreamJoinPrompt?,
        conflictNotice nextConflict: MultiStreamConflictNotice?
    ) {
        if menuBarSound != nextMenuBar {
            menuBarSound = nextMenuBar
        }
        if pendingSoundEndedToast != nextToast {
            pendingSoundEndedToast = nextToast
        }
        if activeMultiStreamJoinPrompt != nextPrompt {
            activeMultiStreamJoinPrompt = nextPrompt
        }
        if multiStreamConflictNotice != nextConflict {
            multiStreamConflictNotice = nextConflict
        }
    }

    // MARK: - Public facade commands

    func start() { driver.start() }
    func stop() { driver.stop() }
    func refresh(connectionId id: String) async { await driver.refresh(connectionId: id) }
    func applyState(_ state: ScreenStateResponse, for id: String) async { await driver.applyState(state, for: id) }
    func ensureViewer() -> (socket: MediaUdpSocket, salt: Data, tagHex: String)? { driver.mediaHost.ensureViewer() }
    func updatePlayWindowAndMenuBar() { driver.updatePlayWindowAndMenuBar() }
    func maintenanceTick(now: Date? = nil) { driver.maintenanceTick(now: now) }

    func evaluateLiveDiagnostics(telemetry: ScreenMediaTelemetry, now: Date? = nil) {
        driver.evaluateLiveDiagnostics(telemetry: telemetry, now: now)
    }

    func tearDownActiveMediaForConnection(_ id: String) {
        driver.mediaOrchestrator.tearDownActiveMediaForConnection(id)
    }

    func seedActiveV8StreamForTesting(_ state: ActiveV8StreamState?, for id: String) {
        driver.multiStream.setActiveStream(state, for: id)
    }

    @discardableResult
    func handleScreenNotGrantedIfNeeded(
        operation: ScreenHttpOperation,
        httpStatus: Int,
        code: String?,
        error: String?,
        for id: String
    ) async -> Bool {
        await driver.handleScreenNotGrantedIfNeeded(
            operation: operation, httpStatus: httpStatus, code: code, error: error, for: id
        )
    }

    package func updateDisplayMetrics(_ metrics: ScreenDisplayMetrics) {
        if playWindow.isOpen, playWindow.displayMetrics != metrics {
            mutatePlayWindow { $0.displayMetrics = metrics }
        }
    }

    package func updateDesktopPreferences(
        connectionId: String,
        clipboardSync: Bool? = nil,
        swapCommandControl: Bool? = nil
    ) {
        guard playWindow.connectionId == connectionId else { return }
        mutatePlayWindow {
            if let clipboardSync {
                $0.clipboardSyncEnabled = clipboardSync
            }
            if let swapCommandControl {
                $0.swapCommandControl = swapCommandControl
            }
        }
    }

    package func perStageTelemetrySnapshot() -> ScreenTelemetrySnapshot {
        driver.mediaHost.perStageTelemetrySnapshot(activeSnap: activeMediaConnectionId.flatMap { snapshots[$0] })
    }

    package func setTelemetryHudEnabled(_ enabled: Bool) {
        guard driver.state.telemetryHudEnabled != enabled else { return }
        driver.state.telemetryHudEnabled = enabled
        driver.reconcileTelemetryTicker()
    }

    package func setAudioStreamPopoverOpen(_ open: Bool) {
        guard driver.state.audioStreamPopoverOpen != open else { return }
        driver.state.audioStreamPopoverOpen = open
        driver.reconcileTelemetryTicker()
    }

    package func playApp(connectionId id: String, appId: String) async { await driver.playApp(connectionId: id, appId: appId) }

    package func showHere(connectionId id: String) async {
        driver.clearLocalEnding(for: id)
        await driver.mediaOrchestrator.stopActivePlaySessionIfNeeded(exceptConnectionId: id)
        let current = snapshots[id]?.state
        let resolved = resolvedStreamSettings(connectionId: id, appId: current?.app?.id ?? "desktop")
        driver.reconfigurator.resetLiveState(for: resolved)
        frameMailbox.pacingMode = resolved.pacingMode
        let metrics = hostBridge.displayMetrics()
        driver.reconfigurator.applyResolvedSessionModeOverride(resolved.sessionMode, for: id)
        let delta = ScreenDecisions.writeDelta(
            for: .showHere,
            currentState: current,
            viewer: driver.mediaHost.viewerDescriptor(metrics: metrics),
            keepStreamId: driver.activeStreamId(for: id),
            quickSettings: resolved.wirePayload(displayWidth: metrics.width, displayHeight: metrics.height),
            sessionMode: resolved.sessionMode.rawValue
        )
        await driver.sendWrite(connectionId: id, delta: delta, openPlayWindowOnSelfVideo: true)
    }

    package func playAppOnCast(connectionId id: String, appId: String, targetId: String) async {
        driver.clearLocalEnding(for: id)
        if let conn = driver.wifi.connections[id], conn.state != .live {
            driver.state.pendingTilePress = (id, appId)
            driver.updatePendingTileState(connectionId: id, appId: appId)
            driver.wifi.connect(to: conn.server, intent: .userInitiated)
            return
        }
        await driver.sendWrite(connectionId: id, delta: ScreenWriteDelta(app: appId, video: targetId), openPlayWindowOnSelfVideo: false)
    }

    package func showOnCast(connectionId id: String, targetId: String) async {
        driver.clearLocalEnding(for: id)
        let delta = ScreenDecisions.writeDelta(
            for: .showOnCast(targetId: targetId), currentState: snapshots[id]?.state, viewer: nil, keepStreamId: nil
        )
        await driver.sendWrite(connectionId: id, delta: delta, openPlayWindowOnSelfVideo: false)
    }

    package func stopPicture(connectionId id: String, alsoStopSoundHere: Bool = false) async {
        await driver.postLegacyStopVideo(keepSoundAlone: !alsoStopSoundHere, for: id)
    }

    package func setSoundHere(connectionId id: String) async { await driver.setSoundHere(connectionId: id) }

    package func setSoundWithScreen(connectionId id: String) async {
        driver.audioRoute.pausedSoundConnectionId = nil
        driver.audioRoute.userLocalSoundMuted = false
        driver.mediaHost.setLocalAudioMuted(false)
        let delta = ScreenDecisions.writeDelta(
            for: .soundWithScreen, currentState: snapshots[id]?.state, viewer: nil, keepStreamId: nil
        )
        await driver.sendWrite(connectionId: id, delta: delta, openPlayWindowOnSelfVideo: false)
    }

    package func setSoundOff(connectionId id: String, keepNowPlayingPaused: Bool = false) async {
        await driver.setSoundOff(connectionId: id, keepNowPlayingPaused: keepNowPlayingPaused)
    }

    package func setLocalSoundMuted(_ muted: Bool) {
        guard driver.audioRoute.userLocalSoundMuted != muted else { return }
        driver.audioRoute.userLocalSoundMuted = muted
        if case let .moonlight(context) = driver.state.activePlaySession {
            hostBridge.setMoonlightLocalMute(hostId: context.hostId, muted: muted)
        } else {
            driver.mediaHost.setLocalAudioMuted(muted)
        }
        driver.updatePlayWindowAndMenuBar()
    }

    package func closeApp(connectionId id: String, appId: String, appName: String) async {
        await driver.writeHandler.performCloseApp(connectionId: id, appId: appId, appName: appName, force: false)
    }

    package func forceCloseApp(connectionId id: String, appId: String, appName: String) async {
        await driver.writeHandler.performCloseApp(connectionId: id, appId: appId, appName: appName, force: true)
    }

    package func dismissStillRunning(connectionId id: String) {
        if var snap = snapshots[id], snap.stillRunningAppId != nil || snap.stillRunningAppName != nil {
            snap.stillRunningAppId = nil
            snap.stillRunningAppName = nil
            snapshots[id] = snap
            driver.updatePlayWindowAndMenuBar()
        }
    }
}
