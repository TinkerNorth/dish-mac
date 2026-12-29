// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.
//
// Protocol-6 screen, sound & apps coordinator: owns per-PC `/api/screen`
// state, single-PC viewer enforcement, in-memory viewer salt & UDP socket,
// orphan self-viewing cleanup, `0x0018 SCREEN_STATE` handling, 2 s Cast
// target polling, display-sleep hold, and Now Playing integration.

import Combine
import DishCore
import Foundation
import Observation
import Security

/// Coordinates protocol-6/7/8 control plane, media-lane sessions, display wake, and Now Playing.
@MainActor
@Observable
package final class ScreenCoordinator {

    /// Zero-copy NV12 frame handoff consumed by `PictureSurfaceView` / `PictureMetalRenderer`.
    package let frameMailbox = ScreenFrameMailbox()

    /// Per-PC snapshots observed by Home Play cards and PC Detail `Screen and sound`.
    package internal(set) var snapshots: [String: PcScreenSnapshot] = [:]
    /// Persisted per-PC screen grants & last-seen apps for offline/connecting Play cards.
    package internal(set) var rememberedGrants: [String: RememberedScreenGrant] = [:]
    /// In-memory set of PCs whose Play card remains visible for this launch even if revoked (D-91).
    package internal(set) var sessionVisiblePlayIds: Set<String> = []
    /// Narrow non-1Hz connection ID currently shown in the Play window (`A34` `Showing here`).
    package internal(set) var playWindowOpenConnectionId: String?
    /// Dedicated Play window state (D-96 structural state — never churns at 2 Hz/60 Hz).
    package internal(set) var playWindow = PlayWindowFacts()
    /// Isolated 2 Hz telemetry slice observed ONLY by `PlayTelemetryHudLeaf` and `PcDetailPictureLeaf`.
    package internal(set) var playTelemetry = ScreenMediaTelemetry()
    /// Isolated 2 Hz D-95 14-field per-stage telemetry slice observed ONLY by `PlayTelemetryHudLeaf` in `Full` mode.
    package internal(set) var playPerStageTelemetry = ScreenTelemetrySnapshot()
    /// Pending Protocol 8 multi-stream join prompt when a PC already has an active viewer.
    package internal(set) var activeMultiStreamJoinPrompt: MultiStreamJoinPrompt?
    /// Explicit Protocol 8 multi-stream 409/503 conflict banner (`MS-MAC-04`: never silent auto-attach).
    package internal(set) var multiStreamConflictNotice: MultiStreamConflictNotice?
    /// Active single-fix Play Window diagnostic state (M-06 / D-102).
    package internal(set) var activeDiagnostic: StreamActiveDiagnostic?
    /// Optional external telemetry provider for Moonlight/Sunshine/Apollo/Vibepollo/Wolf/Punktfunk Play sessions.
    @ObservationIgnored var moonlightTelemetryProvider: ((String) -> (ScreenMediaTelemetry, ScreenTelemetrySnapshot)?)?
    /// Authoritative single owner of the Play Window (MAC-P0-1: eliminates Moonlight/Satellite clobber).
    @ObservationIgnored var activePlaySession: ActivePlaySession = .none
    /// Explicit per-session user override of Game Mode vs Desktop Mode (`D-99`).
    @ObservationIgnored var sessionModeOverrides: [String: ScreenSessionMode] = [:]
    /// Background sound-alone state for `MenuBarExtra` & Dock menu (D-94).
    package internal(set) var menuBarSound = MenuBarSoundFacts()
    /// Pending tier-4 toast for background sound ending out of sight (consumed once on foreground).
    package internal(set) var pendingSoundEndedToast: SoundEndedMessage?

    @ObservationIgnored let wifi: WifiConnectionManager
    @ObservationIgnored let displayWake: ScreenDisplayWakeController
    @ObservationIgnored let nowPlaying: any ScreenNowPlayingGateway
    @ObservationIgnored var nowPlayingTitleProvider: () -> String
    @ObservationIgnored var displayMetricsProvider: () -> ScreenDisplayMetrics
    @ObservationIgnored let audioPlayerFactory: (@Sendable (Int) -> ScreenAudioPlayer)?
    @ObservationIgnored var onSoundEndedToast: ((SoundEndedMessage) -> Void)?
    @ObservationIgnored var onCastTargetGone: ((CastTargetGoneNotice) -> Void)?
    @ObservationIgnored var onOpenPlayWindow: (() -> Void)?
    @ObservationIgnored var onClosePlayWindow: (() -> Void)?
    @ObservationIgnored var onPlaySessionModeChanged: (() -> Void)?
    @ObservationIgnored var onMoonlightStopRequested: ((String) -> Void)?
    @ObservationIgnored var onMoonlightLocalMuteChanged: ((String, Bool) -> Void)?
    @ObservationIgnored var onMoonlightReconfigureRequested: ((String, StreamQuickSettings) async -> Bool)?
    @ObservationIgnored var globalStreamSettingsProvider: () -> StreamQuickSettings = { StreamQuickSettings() }
    @ObservationIgnored var hostCapabilityGateProvider: (String) -> StreamHostCapabilityGate = { _ in .unrestricted }
    @ObservationIgnored var onRemoteClipboardReceived: ((String, String) -> Void)?
    @ObservationIgnored private var clipboardAssemblers: [String: ClipboardChunkAssembler] = [:]
    /// Transient `This session` live settings edited from the Play overlay (D-103).
    @ObservationIgnored var liveSessionQuickSettings: StreamQuickSettings?
    @ObservationIgnored var liveReconfigureState: StreamLiveReconfigureState = .idle
    @ObservationIgnored var liveReconfigureHelperNote: String?
    @ObservationIgnored var multiStreamInfoBanner: String?
    @ObservationIgnored var congestedSince: Date?
    @ObservationIgnored var congestionDismissedForStreamId: UInt32?
    @ObservationIgnored var streamOpenedWithoutPictureAt: Date?
    @ObservationIgnored var diagnosticDismissed: StreamActiveDiagnostic?
    /// Test/instrumentation hook invoked when a new `ScreenMediaSession` is created.
    @ObservationIgnored var onSessionCreated: ((String, UInt32) -> Void)?

    /// Convenience accessor for the active Moonlight Play context when `.moonlight` owns the window.
    var activeMoonlightContext: MoonlightPlayContext? {
        if case let .moonlight(context) = activePlaySession {
            return context
        }
        return nil
    }

    // Viewer identity (in-memory only: viewerSalt is NEVER persisted or logged).
    @ObservationIgnored var viewerSocket: MediaUdpSocket?
    @ObservationIgnored var viewerSalt: Data?
    @ObservationIgnored var viewerTagHex: String?
    @ObservationIgnored var openedStreamKeys: Set<OpenedStreamKey> = []
    @ObservationIgnored var derivedStreamKeys: Set<OpenedStreamKey> = []
    @ObservationIgnored var openingStreamTasks: [OpenedStreamKey: Task<Void, Never>] = [:]

    // Active media session & single-PC tracking.
    @ObservationIgnored var activeSession: ScreenMediaSession?
    @ObservationIgnored var activeMediaConnectionId: String?
    /// Active Protocol 8 stream ID per PC, immune to Guest `GET /api/screen` returning `video: "other"` (`MS-MAC-02`).
    @ObservationIgnored var activeV8StreamIds: [String: UInt32] = [:]
    /// Latest compact v8 stream metadata received directly from HTTP 201 / PATCH (`MS-MAC-01`).
    @ObservationIgnored var activeV8StreamDetails: [String: MultiStreamEntryDto] = [:]
    /// Latest live v8 audio route applied for this Mac per PC (`with_stream | both | pc_only | off`).
    @ObservationIgnored var activeV8AudioRoutes: [String: MultiStreamAudioRoute] = [:]
    /// Latest v8 delivered audio channel count cached from HTTP 201 / PATCH (survives Guest `stream: nil`).
    @ObservationIgnored var activeV8AudioChannels: [String: Int] = [:]
    /// Latest v8 PC-captured audio channel count cached from HTTP 201 / PATCH (survives Guest `stream: nil`).
    @ObservationIgnored var activeV8CapturedChannels: [String: Int] = [:]
    @ObservationIgnored var pausedSoundConnectionId: String?
    @ObservationIgnored var writeInFlightCount: [String: Int] = [:]
    @ObservationIgnored var lastOrphanCleanupEpoch: [String: UInt32] = [:]
    @ObservationIgnored var pendingTilePress: (connectionId: String, appId: String)?
    @ObservationIgnored var localEndingTimers: [String: Date] = [:]
    @ObservationIgnored var closingTrackers: [String: ClosingAppTracker] = [:]
    @ObservationIgnored var couldntPlaySoundTimers: [String: Date] = [:]
    @ObservationIgnored var soundOffBannerTimers: [String: Date] = [:]
    @ObservationIgnored var lastObservedAudioRoute: [String: ScreenAudioRoute?] = [:]
    @ObservationIgnored var telemetryHudEnabled = false
    @ObservationIgnored var audioStreamPopoverOpen = false
    @ObservationIgnored var userLocalSoundMuted = false
    @ObservationIgnored var telemetryTickTask: Task<Void, Never>?
    @ObservationIgnored var pendingSoundEndedToastAt: Date?
    @ObservationIgnored var lastObservedPublishedFrames: Int64 = 0
    @ObservationIgnored var lastAppliedScreenEpoch: [String: UInt32] = [:]
    @ObservationIgnored var lastNotifiedEndedEpoch: [String: UInt32] = [:]
    @ObservationIgnored var observedConnections: [String: ObservedConnectionState] = [:]
    @ObservationIgnored var connectionObservers: [String: (instance: ObjectIdentifier, token: AnyCancellable)] = [:]
    @ObservationIgnored var targetsPollTask: Task<Void, Never>?
    @ObservationIgnored var targetsPollConnectionId: String?
    @ObservationIgnored var maintenanceTask: Task<Void, Never>?
    @ObservationIgnored var isAppActive = true
    @ObservationIgnored var cancellables = Set<AnyCancellable>()

    init(
        wifi: WifiConnectionManager,
        displayWake: ScreenDisplayWakeController = ScreenDisplayWakeController(),
        nowPlaying: any ScreenNowPlayingGateway = NoopScreenNowPlayingGateway(),
        nowPlayingTitleProvider: @escaping () -> String = { "PC sound" },
        displayMetricsProvider: @escaping () -> ScreenDisplayMetrics = { ScreenDisplayMetrics() },
        audioPlayerFactory: (@Sendable (Int) -> ScreenAudioPlayer)? = nil
    ) {
        self.wifi = wifi
        self.displayWake = displayWake
        self.nowPlaying = nowPlaying
        self.nowPlayingTitleProvider = nowPlayingTitleProvider
        self.displayMetricsProvider = displayMetricsProvider
        self.audioPlayerFactory = audioPlayerFactory
    }

    /// Start observing Wi-Fi connections, `0x0018 SCREEN_STATE`, and 1 Hz maintenance.
    func start() {
        refreshRememberedGrants()
        wifi.connectionsPublisher
            .sink { [weak self] pool in
                self?.wireConnections(pool)
            }
            .store(in: &cancellables)
        wireConnections(wifi.connections)
        startMaintenanceLoop()
    }

    func refreshRememberedGrants() {
        let next = wifi.store.allScreenGrants()
        if rememberedGrants != next {
            rememberedGrants = next
        }
        for (id, grant) in next where grant.granted {
            sessionVisiblePlayIds.insert(id)
        }
        let knownIds = Set(wifi.connections.keys).union(next.keys)
        sessionVisiblePlayIds = sessionVisiblePlayIds.intersection(knownIds)
    }

    /// Tear down all background tasks, media sessions, display wake, and Now Playing.
    func stop() {
        maintenanceTask?.cancel()
        maintenanceTask = nil
        telemetryTickTask?.cancel()
        telemetryTickTask = nil
        targetsPollTask?.cancel()
        targetsPollTask = nil
        connectionObservers.removeAll()
        observedConnections.removeAll()
        lastAppliedScreenEpoch.removeAll()
        lastOrphanCleanupEpoch.removeAll()
        stopMediaSession(closeSocket: true)
        displayWake.release()
        nowPlaying.update(state: .inactive, onPlay: {}, onPause: {})
    }

    /// The viewer tag currently held in memory by this process (for `ScreenDecisions`).
    package var heldViewerTagHex: String? {
        viewerTagHex
    }

    /// Lock-free canonical D-95 per-stage telemetry snapshot for the active stream
    /// (merging live wire/decode/render atomics with cached host pipeline descriptors).
    package func perStageTelemetrySnapshot() -> ScreenTelemetrySnapshot {
        let activeSnap = activeMediaConnectionId.flatMap { snapshots[$0] }
        let stream = activeSnap?.state?.stream
        let pipeline = activeSnap?.access.hostPipeline
        let encoderName = stream?.telemetry?.encoderName ?? pipeline?.encoderName
        var snap = activeSession?.perStageTelemetrySnapshot(encoderName: encoderName) ?? ScreenTelemetrySnapshot()
        if snap.displayMode == nil {
            snap.displayMode = stream?.telemetry?.displayMode ?? stream?.video?.displayMode ?? pipeline?.strategyActive
        }
        if snap.strategyActive == nil {
            snap.strategyActive = stream?.telemetry?.strategyActive ?? pipeline?.strategyActive
        }
        if snap.soundStrategyActive == nil {
            snap.soundStrategyActive = stream?.telemetry?.soundStrategyActive
                ?? stream?.audio?.soundStrategy
                ?? pipeline?.soundStrategyActive
        }
        if !snap.softwareEncoder {
            snap.softwareEncoder = stream?.telemetry?.softwareEncoder ?? pipeline?.softwareEncoder ?? false
        }
        return snap
    }

    // MARK: - Connection wiring

    private func wireConnections(_ pool: [String: WifiConnection]) {
        for (id, conn) in pool {
            wireConnectionCallbacks(id: id, conn: conn)
            let identity = ObjectIdentifier(conn)
            if connectionObservers[id]?.instance != identity {
                let token = conn.changed.sink { [weak self, weak conn] in
                    guard let self, let conn else { return }
                    handleConnectionObserved(id: id, conn: conn)
                }
                connectionObservers[id] = (identity, token)
            }
            handleConnectionObserved(id: id, conn: conn)
        }
        pruneRemovedConnections(validIds: Set(pool.keys))
        refreshRememberedGrants()
    }

    private func wireConnectionCallbacks(id: String, conn: WifiConnection) {
        conn.onScreenStateNotice = { [weak self] epoch in
            guard let self else { return }
            let lastRead = snapshots[id]?.state?.epoch ?? conn.lastScreenEpoch
            if epoch != lastRead || snapshots[id]?.state == nil {
                Task { @MainActor [weak self] in await self?.refresh(connectionId: id) }
            }
        }
        conn.onScreenGrantChanged = { [weak self, weak conn] in
            guard let self, let conn else { return }
            handleConnectionObserved(id: id, conn: conn)
        }
        conn.onSessionModeNotice = { [weak self] packet in
            self?.handleSessionModeNotice(id: id, packet: packet)
        }
        conn.onClipboardChunk = { [weak self] chunk in
            self?.handleClipboardChunk(id: id, chunk: chunk)
        }
    }

    private func handleSessionModeNotice(id: String, packet: SessionModePacket) {
        if packet.reason != .userOverride {
            sessionModeOverrides.removeValue(forKey: id)
        }
        if playWindow.isOpen, playWindow.connectionId == id, playWindow.sessionMode != packet.mode {
            var next = playWindow
            next.sessionMode = packet.mode
            playWindow = next
            onPlaySessionModeChanged?()
        }
    }

    private func handleClipboardChunk(id: String, chunk: ClipboardChunkPacket) {
        guard wifi.store.clipboardSyncEnabled(for: id) else { return }
        var assembler = clipboardAssemblers[id] ?? ClipboardChunkAssembler()
        if let text = assembler.ingest(chunk) {
            onRemoteClipboardReceived?(id, text)
        }
        clipboardAssemblers[id] = assembler
    }

    private func pruneRemovedConnections(validIds: Set<String>) {
        for staleId in Array(connectionObservers.keys) where !validIds.contains(staleId) {
            connectionObservers.removeValue(forKey: staleId)
            observedConnections.removeValue(forKey: staleId)
            lastAppliedScreenEpoch.removeValue(forKey: staleId)
            lastOrphanCleanupEpoch.removeValue(forKey: staleId)
            clipboardAssemblers.removeValue(forKey: staleId)
        }
        for staleId in Array(snapshots.keys) where !validIds.contains(staleId) {
            snapshots.removeValue(forKey: staleId)
            if activeMediaConnectionId == staleId {
                stopMediaSession(closeSocket: false)
                if playWindow.isOpen, playWindow.connectionId == staleId {
                    closePlayWindowUI()
                }
                updatePlayWindowAndMenuBar()
            }
            if pausedSoundConnectionId == staleId {
                pausedSoundConnectionId = nil
                updatePlayWindowAndMenuBar()
            }
        }
    }

    func syncAccess(for id: String, conn: WifiConnection) {
        var snap = snapshots[id] ?? PcScreenSnapshot(connectionId: id)
        snap.access = conn.screenAccess
        snapshots[id] = snap
    }
}
