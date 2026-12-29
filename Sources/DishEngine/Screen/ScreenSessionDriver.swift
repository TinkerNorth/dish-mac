// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishKernel
import Foundation

/// Internal state sink updated by `ScreenSessionDriver` so `ScreenCoordinator`
/// remains a thin non-`@Observable` facade with strictly `private(set)` UI slices.
@MainActor
protocol ScreenCoordinatorStateSink: AnyObject {
    var snapshots: [String: PcScreenSnapshot] { get set }
    var rememberedGrants: [String: RememberedScreenGrant] { get set }
    var sessionVisiblePlayIds: Set<String> { get set }
    var playWindow: PlayWindowFacts { get }
    var activeDiagnostic: StreamActiveDiagnostic? { get }

    func applyProjectedPlayWindow(_ nextWindow: PlayWindowFacts)

    func mutatePlayWindow(_ mutate: (inout PlayWindowFacts) -> Void)

    func publishTelemetry(summary: ScreenMediaTelemetry, perStage: ScreenTelemetrySnapshot?)

    func publishActiveDiagnostic(_ diagnostic: StreamActiveDiagnostic?)

    func publishAudioAndPrompts(
        menuBarSound: MenuBarSoundFacts,
        pendingSoundEndedToast: SoundEndedMessage?,
        joinPrompt: MultiStreamJoinPrompt?,
        conflictNotice: MultiStreamConflictNotice?
    )
}

/// Consolidated mutable driver session flags kept inside a single value struct.
struct ScreenDriverState {
    var activePlaySession: ActivePlaySession = .none
    var pendingTilePress: (connectionId: String, appId: String)?
    var telemetryHudEnabled = false
    var audioStreamPopoverOpen = false
}

/// Coordinates all Screen collaborators, link transitions, epoch convergence,
/// Play Window projection, and exhaustive `ScreenSessionReducer` effect execution.
@MainActor
final class ScreenSessionDriver {

    let wifi: WifiConnectionManager
    let restGateway: any ScreenRestGateway
    let grants: any ScreenGrantRepository
    let hostBridge: any ScreenHostBridge
    let mediaHost: ScreenMediaLifecycleHost
    let multiStream: ScreenMultiStreamCoordinator
    let audioRoute: ScreenAudioRouteController
    let castController: ScreenCastController
    let closeAndWatch: ScreenAppCloseAndWatchCoordinator
    let reconfigurator: StreamSettingsReconfigurator
    let connectionBridge: ScreenConnectionBridge
    let mediaOrchestrator = ScreenSessionMediaOrchestrator()
    let writeHandler = ScreenSessionWriteHandler()

    weak var sink: (any ScreenCoordinatorStateSink)?
    var state = ScreenDriverState()

    init(
        wifi: WifiConnectionManager,
        restGateway: any ScreenRestGateway,
        grants: any ScreenGrantRepository,
        hostBridge: any ScreenHostBridge,
        displayWake: ScreenDisplayWakeController,
        nowPlaying: any ScreenNowPlayingGateway,
        audioOutputInfo: any AudioOutputInfoProviding,
        clock: any ClockPort,
        ticker: any MainActorTicker,
        audioPlayerFactory: (@Sendable (Int) -> ScreenAudioPlayer)?
    ) {
        self.wifi = wifi
        self.restGateway = restGateway
        self.grants = grants
        self.hostBridge = hostBridge
        mediaHost = ScreenMediaLifecycleHost(displayWake: displayWake, audioPlayerFactory: audioPlayerFactory)
        multiStream = ScreenMultiStreamCoordinator(restGateway: restGateway)
        audioRoute = ScreenAudioRouteController(nowPlaying: nowPlaying, audioOutputInfo: audioOutputInfo, clock: clock)
        castController = ScreenCastController(restGateway: restGateway, ticker: ticker)
        closeAndWatch = ScreenAppCloseAndWatchCoordinator(clock: clock, ticker: ticker)
        reconfigurator = StreamSettingsReconfigurator(restGateway: restGateway, grants: grants)
        connectionBridge = ScreenConnectionBridge()
        mediaOrchestrator.driver = self
        writeHandler.driver = self
    }

    var activeMoonlightContext: MoonlightPlayContext? {
        if case let .moonlight(context) = state.activePlaySession {
            return context
        }
        return nil
    }

    var hasActiveScreenToFlushOnQuit: Bool {
        writeHandler.quitStopDelta() != nil || !multiStream.activeV8Streams.isEmpty || activeMoonlightContext != nil
    }

    func start() {
        refreshRememberedGrants()
        connectionBridge.start(wifi: wifi, grants: grants, callbacks: makeConnectionCallbacks())
        closeAndWatch.startMaintenanceLoop { [weak self] in self?.maintenanceTick() }
    }

    func stop() {
        closeAndWatch.stop()
        castController.stop()
        connectionBridge.stop()
        mediaHost.stopMediaSession(closeSocket: true)
        mediaHost.displayWake.release()
        audioRoute.resetForStop()
        syncPublishedOutputs()
    }

    func refreshRememberedGrants() {
        guard let sink else { return }
        let next = grants.allScreenGrants()
        if sink.rememberedGrants != next {
            sink.rememberedGrants = next
        }
        for (id, grant) in next where grant.granted {
            sink.sessionVisiblePlayIds.insert(id)
        }
        sink.sessionVisiblePlayIds = sink.sessionVisiblePlayIds.intersection(Set(wifi.connections.keys).union(next.keys))
    }

    func syncPublishedOutputs() {
        sink?.publishAudioAndPrompts(
            menuBarSound: audioRoute.menuBarSound,
            pendingSoundEndedToast: audioRoute.pendingSoundEndedToast,
            joinPrompt: multiStream.activeJoinPrompt,
            conflictNotice: multiStream.conflictNotice
        )
    }

    func setActiveDiagnostic(_ diagnostic: StreamActiveDiagnostic?) {
        closeAndWatch.diagnostics.setActiveDiagnostic(diagnostic)
        sink?.publishActiveDiagnostic(diagnostic)
    }

    func resetDiagnosticsForNewStream() {
        closeAndWatch.diagnostics.resetForNewStream(now: closeAndWatch.clock.now())
        sink?.publishActiveDiagnostic(nil)
    }

    func closePlayWindowUI() {
        sink?.mutatePlayWindow { $0.isOpen = false }
        reconcileTelemetryTicker()
        mediaHost.displayWake.setWindowState(visible: false, miniaturized: false)
        hostBridge.handleScreenEvent(.closePlayWindow)
    }

    func activeStreamId(for id: String) -> UInt32? {
        multiStream.activeV8Streams[id]?.streamId
            ?? (mediaHost.activeMediaConnectionId == id ? mediaHost.activeSession?.streamId : nil)
    }

    func refresh(connectionId id: String) async {
        guard let reply = await restGateway.fetchScreenState(for: id) else { return }
        if await handleScreenNotGrantedIfNeeded(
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

    @discardableResult
    func handleScreenNotGrantedIfNeeded(
        operation: ScreenHttpOperation,
        httpStatus: Int,
        code: String?,
        error: String?,
        for id: String
    ) async -> Bool {
        guard httpStatus == 403, ScreenMultiStreamCoordinator.isScreenNotGrantedError(code: code, error: error) else {
            return false
        }

        let payload = ScreenHttpErrorPayload(
            operation: operation,
            status: httpStatus,
            code: ProtocolConstants.screenNotGrantedCode,
            error: error ?? ""
        )
        await multiStream.dispatch(.httpError(payload), for: id, executor: self)
        syncPublishedOutputs()
        return true
    }

    func applyState(_ state: ScreenStateResponse, for id: String) async {
        guard connectionBridge.shouldAcceptEpoch(state.epoch, for: id) else { return }
        writeHandler.recordAppliedSnapshot(state: state, for: id)
        await multiStream.dispatch(.serverStateRefreshed(state), for: id, executor: self)
        if let cleanup = connectionBridge.orphanCleanupDeltaIfNeeded(
            state: state,
            for: id,
            heldViewerTagHex: mediaHost.heldViewerTagHex
        ) {
            Task { @MainActor [weak self] in
                await self?.sendWrite(connectionId: id, delta: cleanup, openPlayWindowOnSelfVideo: false)
            }
            updatePlayWindowAndMenuBar()
            return
        }
        audioRoute.handleSoundEndingNotice(state: state, for: id) { [weak self] msg in
            self?.hostBridge.handleScreenEvent(.soundEndedToast(msg))
        }
        await mediaOrchestrator.reconcileMediaSession(state: state, for: id)
        updatePlayWindowAndMenuBar()
    }

    func reconcileTelemetryTicker() {
        let hasLiveMedia = mediaHost.activeSession != nil || activeMoonlightContext != nil
        let shouldRun = (sink?.playWindow.isOpen ?? false) && hasLiveMedia
        closeAndWatch.reconcileTelemetryTicker(shouldRun: shouldRun) { [weak self] in
            self?.refreshPlayTelemetrySnapshot()
        }
    }

    func refreshPlayTelemetrySnapshot(now: Date? = nil) {
        let timestamp = now ?? closeAndWatch.clock.now()
        if case let .moonlight(moon) = state.activePlaySession {
            if let (summary, perStage) = hostBridge.moonlightTelemetry(hostId: moon.hostId) {
                sink?.publishTelemetry(summary: summary, perStage: perStage)
                syncCongestionEdge(summary, now: timestamp)
            }
            return
        }

        let activeId = mediaHost.activeMediaConnectionId
        let activeSnap = activeId.flatMap { sink?.snapshots[$0] }
        let next = currentTelemetrySnapshot(activeSnap: activeSnap, activeState: activeSnap?.state)
        let nextPerStage = mediaHost.perStageTelemetrySnapshot(activeSnap: activeSnap)
        sink?.publishTelemetry(summary: next, perStage: nextPerStage)
        syncCongestionEdge(next, now: timestamp)
    }

    func evaluateLiveDiagnostics(telemetry: ScreenMediaTelemetry, now: Date? = nil) {
        let timestamp = now ?? closeAndWatch.clock.now()
        let isSatelliteOpen: Bool
        let mediaPort: Int
        if case let .satellite(satId) = state.activePlaySession, sink?.playWindow.isOpen == true {
            isSatelliteOpen = true
            mediaPort = Int(sink?.snapshots[satId]?.state?.stream?.port ?? ProtocolConstants.defaultScreenPort)
        } else {
            isSatelliteOpen = false
            mediaPort = Int(ProtocolConstants.defaultScreenPort)
        }

        let next = closeAndWatch.diagnostics.evaluate(
            telemetry: telemetry,
            isSatellitePlayOpen: isSatelliteOpen,
            mediaPort: mediaPort,
            currentStreamId: mediaHost.activeSession?.streamId ?? 0,
            now: timestamp
        )
        sink?.publishActiveDiagnostic(next)
    }

    func maintenanceTick(now: Date? = nil) {
        guard let sink else { return }
        let timestamp = now ?? closeAndWatch.clock.now()
        audioRoute.pruneExpiredPendingToast(now: timestamp)
        var snaps = sink.snapshots
        let changed = closeAndWatch.maintenanceTick(
            now: timestamp,
            snapshots: &snaps,
            displayWake: mediaHost.displayWake,
            frameMailbox: mediaHost.frameMailbox
        )
        sink.snapshots = snaps
        if mediaHost.activeSession != nil || changed {
            updatePlayWindowAndMenuBar()
        }
        if let pending = state.pendingTilePress,
           let conn = wifi.connections[pending.connectionId],
           conn.state == .idle || conn.state == .stale
        {
            state.pendingTilePress = nil
            updatePendingTileState(connectionId: pending.connectionId, appId: nil)
        }
        syncPublishedOutputs()
    }

    func updatePlayWindowAndMenuBar() {
        guard let sink else { return }
        let activeId = mediaHost.activeMediaConnectionId
        let activeSnap = activeId.flatMap { sink.snapshots[$0] }
        let activeState = activeSnap?.state
        let conn = activeId.flatMap { wifi.connections[$0] }
        let pcName = conn.map { $0.server.name.isEmpty ? $0.server.ip : $0.server.name } ?? ""
        let hasV8SelfStream = activeId.flatMap { multiStream.activeV8Streams[$0] } != nil
        let holdingSatelliteVideo = activeId != nil
            && (activeState?.video == .selfDevice || hasV8SelfStream)
            && mediaHost.activeSession?.hasVideo == true
        let isSatellitePlayActive: Bool = if case let .satellite(satId) = state.activePlaySession, satId == activeId {
            holdingSatelliteVideo
        } else {
            false
        }

        let holdingSoundAlone = activeState?.audio.on == .selfDevice && !isSatellitePlayActive
        _ = audioRoute.updateMenuBarSound(holdingSoundAlone: holdingSoundAlone, activeId: activeId, pcName: pcName)
        projectActivePlayWindow(
            activeId: activeId,
            activeSnap: activeSnap,
            activeState: activeState,
            pcName: pcName,
            holdingSatelliteVideo: holdingSatelliteVideo
        )
        reconcileTelemetryTicker()
        audioRoute.syncNowPlaying(
            holdingSoundAlone: holdingSoundAlone,
            activeId: activeId,
            snapshots: sink.snapshots,
            title: hostBridge.nowPlayingTitle(),
            onPlay: { [weak self] cid in await self?.setSoundHere(connectionId: cid) },
            onPause: { [weak self] cid in await self?.setSoundOff(connectionId: cid, keepNowPlayingPaused: true) }
        )
        syncPublishedOutputs()
    }

    func sendWrite(connectionId id: String, delta: ScreenWriteDelta, openPlayWindowOnSelfVideo: Bool) async {
        await writeHandler.sendWrite(connectionId: id, delta: delta, openPlayWindowOnSelfVideo: openPlayWindowOnSelfVideo)
    }

    func setSoundHere(connectionId id: String) async {
        await writeHandler.setSoundHere(connectionId: id)
    }

    func setSoundOff(connectionId id: String, keepNowPlayingPaused: Bool) async {
        await writeHandler.setSoundOff(connectionId: id, keepNowPlayingPaused: keepNowPlayingPaused)
    }

    func playApp(connectionId id: String, appId: String) async {
        await writeHandler.playApp(connectionId: id, appId: appId)
    }

    func recordLocalEnding(_ ending: LocalPictureEnding, for id: String) {
        guard let sink else { return }
        var snaps = sink.snapshots
        closeAndWatch.recordLocalEnding(ending, for: id, snapshots: &snaps)
        sink.snapshots = snaps
    }

    func clearLocalEnding(for id: String) {
        guard let sink else { return }
        var snaps = sink.snapshots
        closeAndWatch.clearLocalEnding(for: id, snapshots: &snaps)
        sink.snapshots = snaps
    }

    func updatePendingTileState(connectionId id: String, appId: String?) {
        guard let sink else { return }
        var snap = sink.snapshots[id] ?? PcScreenSnapshot(connectionId: id)
        snap.pendingTileAppId = appId
        sink.snapshots[id] = snap
    }
}
