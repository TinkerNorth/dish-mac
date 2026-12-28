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

/// Per-PC snapshot exposed to narrow `@Observable` UI slices.
package struct PcScreenSnapshot: Equatable, Sendable {
    package var connectionId: String
    package var access: ScreenAccessFacts
    package var state: ScreenStateResponse?
    package var localEnding: LocalPictureEnding?
    package var pendingTileAppId: String?
    package var closingAppId: String?
    package var stillRunningAppId: String?
    package var stillRunningAppName: String?
    package var couldntPlaySound: Bool
    package var soundOffBannerActive: Bool
    package var targets: [ScreenTarget]
    package var targetsSearching: Bool

    package init(
        connectionId: String,
        access: ScreenAccessFacts = ScreenAccessFacts(),
        state: ScreenStateResponse? = nil,
        localEnding: LocalPictureEnding? = nil,
        pendingTileAppId: String? = nil,
        closingAppId: String? = nil,
        stillRunningAppId: String? = nil,
        stillRunningAppName: String? = nil,
        couldntPlaySound: Bool = false,
        soundOffBannerActive: Bool = false,
        targets: [ScreenTarget] = [],
        targetsSearching: Bool = false
    ) {
        self.connectionId = connectionId
        self.access = access
        self.state = state
        self.localEnding = localEnding
        self.pendingTileAppId = pendingTileAppId
        self.closingAppId = closingAppId
        self.stillRunningAppId = stillRunningAppId
        self.stillRunningAppName = stillRunningAppName
        self.couldntPlaySound = couldntPlaySound
        self.soundOffBannerActive = soundOffBannerActive
        self.targets = targets
        self.targetsSearching = targetsSearching
    }
}

/// Narrow observable state for the D-94 dedicated Play window.
package struct PlayWindowFacts: Equatable, Sendable {
    package var isOpen: Bool
    package var connectionId: String?
    package var pcName: String
    package var appId: String?
    package var appName: String
    package var isDesktop: Bool
    package var isStarting: Bool
    package var isStoppedResponding: Bool
    package var isCaptureBlocked: Bool
    package var hasFirstPicture: Bool
    package var closingAppName: String?
    package var stillRunningAppId: String?
    package var stillRunningAppName: String?
    package var audioRoute: ScreenAudioRoute?
    package var audioOn: ScreenAudioPlace
    package var hostSoundSupported: Bool
    package var couldntPlaySound: Bool
    package var soundOffBannerActive: Bool
    package var telemetry: ScreenMediaTelemetry
    package var sessionMode: ScreenSessionMode
    package var isMoonlight: Bool
    package var switchableApps: [ScreenApp]
    package var quickSettings: StreamQuickSettings
    package var liveReconfigureState: StreamLiveReconfigureState
    package var liveReconfigureHelperNote: String?
    package var hostCapabilities: StreamHostCapabilityGate
    package var displayMetrics: ScreenDisplayMetrics
    package var clipboardSyncEnabled: Bool
    package var swapCommandControl: Bool
    package var audioStream: PlayAudioStreamFacts

    package init(
        isOpen: Bool = false,
        connectionId: String? = nil,
        pcName: String = "",
        appId: String? = nil,
        appName: String = "",
        isDesktop: Bool = true,
        isStarting: Bool = false,
        isStoppedResponding: Bool = false,
        isCaptureBlocked: Bool = false,
        hasFirstPicture: Bool = false,
        closingAppName: String? = nil,
        stillRunningAppId: String? = nil,
        stillRunningAppName: String? = nil,
        audioRoute: ScreenAudioRoute? = .picture,
        audioOn: ScreenAudioPlace = .none,
        hostSoundSupported: Bool = true,
        couldntPlaySound: Bool = false,
        soundOffBannerActive: Bool = false,
        telemetry: ScreenMediaTelemetry = ScreenMediaTelemetry(),
        sessionMode: ScreenSessionMode = .game,
        isMoonlight: Bool = false,
        switchableApps: [ScreenApp] = [],
        quickSettings: StreamQuickSettings = StreamQuickSettings(),
        liveReconfigureState: StreamLiveReconfigureState = .idle,
        liveReconfigureHelperNote: String? = nil,
        hostCapabilities: StreamHostCapabilityGate = .unrestricted,
        displayMetrics: ScreenDisplayMetrics = ScreenDisplayMetrics(),
        clipboardSyncEnabled: Bool = false,
        swapCommandControl: Bool = false,
        audioStream: PlayAudioStreamFacts = PlayAudioStreamFacts()
    ) {
        self.isOpen = isOpen
        self.connectionId = connectionId
        self.pcName = pcName
        self.appId = appId
        self.appName = appName
        self.isDesktop = isDesktop
        self.isStarting = isStarting
        self.isStoppedResponding = isStoppedResponding
        self.isCaptureBlocked = isCaptureBlocked
        self.hasFirstPicture = hasFirstPicture
        self.closingAppName = closingAppName
        self.stillRunningAppId = stillRunningAppId
        self.stillRunningAppName = stillRunningAppName
        self.audioRoute = audioRoute
        self.audioOn = audioOn
        self.hostSoundSupported = hostSoundSupported
        self.couldntPlaySound = couldntPlaySound
        self.soundOffBannerActive = soundOffBannerActive
        self.telemetry = telemetry
        self.sessionMode = sessionMode
        self.isMoonlight = isMoonlight
        self.switchableApps = switchableApps
        self.quickSettings = quickSettings
        self.liveReconfigureState = liveReconfigureState
        self.liveReconfigureHelperNote = liveReconfigureHelperNote
        self.hostCapabilities = hostCapabilities
        self.displayMetrics = displayMetrics
        self.clipboardSyncEnabled = clipboardSyncEnabled
        self.swapCommandControl = swapCommandControl
        self.audioStream = audioStream
    }
}

/// Narrow observable state for menu bar & Dock while holding PC sound alone.
package struct MenuBarSoundFacts: Equatable, Sendable {
    package var connectionId: String?
    package var pcName: String?
    package var isHoldingSoundAlone: Bool

    package init(connectionId: String? = nil, pcName: String? = nil, isHoldingSoundAlone: Bool = false) {
        self.connectionId = connectionId
        self.pcName = pcName
        self.isHoldingSoundAlone = isHoldingSoundAlone
    }
}

/// Composite key ensuring a given `(connectionId, streamId)` is opened at most
/// once per viewer salt (prevents AEAD nonce reuse on concurrent refreshes).
struct OpenedStreamKey: Hashable, Sendable {
    let connectionId: String
    let streamId: UInt32
}

/// Last observed link/grant state per pooled connection for edge detection.
struct ObservedConnectionState: Equatable {
    var state: SessionState
    var screenGranted: Bool
}

/// Tracks an in-flight polite app close (`DELETE /api/screen/apps/{id}`).
struct ClosingAppTracker {
    let appId: String
    let appName: String
    let startedAt: Date
    var sawClosingTrue: Bool
    var deleteCompleted: Bool
}

/// Metadata for an active Moonlight-family stream shown in the unified Play Window.
package struct MoonlightPlayContext: Equatable, Sendable {
    package var hostId: String
    package var pcName: String
    package var appId: String
    package var appName: String
    package var isDesktop: Bool
    package var switchableApps: [ScreenApp]
    package var quickSettings: StreamQuickSettings

    package init(
        hostId: String,
        pcName: String,
        appId: String,
        appName: String,
        isDesktop: Bool,
        switchableApps: [ScreenApp],
        quickSettings: StreamQuickSettings
    ) {
        self.hostId = hostId
        self.pcName = pcName
        self.appId = appId
        self.appName = appName
        self.isDesktop = isDesktop
        self.switchableApps = switchableApps
        self.quickSettings = quickSettings
    }
}

/// Coordinates protocol-6 control plane, media-lane sessions, display wake, and Now Playing.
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
    /// Optional external telemetry provider for Moonlight/Sunshine/Apollo/Vibepollo/Wolf/Punktfunk Play sessions.
    @ObservationIgnored var moonlightTelemetryProvider: ((String) -> (ScreenMediaTelemetry, ScreenTelemetrySnapshot)?)?
    /// Active Moonlight Play Window metadata (when Play Window displays a Moonlight-family host).
    @ObservationIgnored var activeMoonlightPlay: MoonlightPlayContext?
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
    @ObservationIgnored var onOpenPlayWindow: (() -> Void)?
    @ObservationIgnored var onClosePlayWindow: (() -> Void)?
    @ObservationIgnored var onMoonlightStopRequested: ((String) -> Void)?
    @ObservationIgnored var onMoonlightReconfigureRequested: ((String, StreamQuickSettings) async -> Bool)?
    @ObservationIgnored var globalStreamSettingsProvider: () -> StreamQuickSettings = { StreamQuickSettings() }
    @ObservationIgnored var hostCapabilityGateProvider: (String) -> StreamHostCapabilityGate = { _ in .unrestricted }
    @ObservationIgnored var onRemoteClipboardReceived: ((String, String) -> Void)?
    @ObservationIgnored private var clipboardAssemblers: [String: ClipboardChunkAssembler] = [:]
    /// Transient `This session` live settings edited from the Play overlay (D-103).
    @ObservationIgnored var liveSessionQuickSettings: StreamQuickSettings?
    @ObservationIgnored var liveReconfigureState: StreamLiveReconfigureState = .idle
    @ObservationIgnored var liveReconfigureHelperNote: String?
    /// Test/instrumentation hook invoked when a new `ScreenMediaSession` is created.
    @ObservationIgnored var onSessionCreated: ((String, UInt32) -> Void)?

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
