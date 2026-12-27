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
    package var stillRunningAppName: String?
    package var couldntPlaySound: Bool
    package var targets: [ScreenTarget]
    package var targetsSearching: Bool

    package init(
        connectionId: String,
        access: ScreenAccessFacts = ScreenAccessFacts(),
        state: ScreenStateResponse? = nil,
        localEnding: LocalPictureEnding? = nil,
        pendingTileAppId: String? = nil,
        closingAppId: String? = nil,
        stillRunningAppName: String? = nil,
        couldntPlaySound: Bool = false,
        targets: [ScreenTarget] = [],
        targetsSearching: Bool = false
    ) {
        self.connectionId = connectionId
        self.access = access
        self.state = state
        self.localEnding = localEnding
        self.pendingTileAppId = pendingTileAppId
        self.closingAppId = closingAppId
        self.stillRunningAppName = stillRunningAppName
        self.couldntPlaySound = couldntPlaySound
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
    package var stillRunningAppName: String?
    package var audioRoute: ScreenAudioRoute?
    package var audioOn: ScreenAudioPlace
    package var hostSoundSupported: Bool
    package var couldntPlaySound: Bool
    package var telemetry: ScreenMediaTelemetry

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
        stillRunningAppName: String? = nil,
        audioRoute: ScreenAudioRoute? = .picture,
        audioOn: ScreenAudioPlace = .none,
        hostSoundSupported: Bool = true,
        couldntPlaySound: Bool = false,
        telemetry: ScreenMediaTelemetry = ScreenMediaTelemetry()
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
        self.stillRunningAppName = stillRunningAppName
        self.audioRoute = audioRoute
        self.audioOn = audioOn
        self.hostSoundSupported = hostSoundSupported
        self.couldntPlaySound = couldntPlaySound
        self.telemetry = telemetry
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
    var sawClosingTrue: Bool
    var deleteCompleted: Bool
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
    /// Dedicated Play window state (D-94).
    package internal(set) var playWindow = PlayWindowFacts()
    /// Background sound-alone state for `MenuBarExtra` & Dock menu (D-94).
    package internal(set) var menuBarSound = MenuBarSoundFacts()
    /// Pending tier-4 toast for background sound ending out of sight (consumed once on foreground).
    package internal(set) var pendingSoundEndedToast: SoundEndedMessage?

    @ObservationIgnored let wifi: WifiConnectionManager
    @ObservationIgnored let displayWake: ScreenDisplayWakeController
    @ObservationIgnored let nowPlaying: any ScreenNowPlayingGateway
    @ObservationIgnored var nowPlayingTitleProvider: () -> String
    @ObservationIgnored var displayMetricsProvider: () -> ScreenDisplayMetrics
    @ObservationIgnored let audioPlayerFactory: @Sendable () -> ScreenAudioPlayer
    @ObservationIgnored var onSoundEndedToast: ((SoundEndedMessage) -> Void)?
    @ObservationIgnored var onOpenPlayWindow: (() -> Void)?
    @ObservationIgnored var onClosePlayWindow: (() -> Void)?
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
    @ObservationIgnored var stillRunningTimers: [String: Date] = [:]
    @ObservationIgnored var couldntPlaySoundTimers: [String: Date] = [:]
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
        audioPlayerFactory: @escaping @Sendable () -> ScreenAudioPlayer = { ScreenAudioPlayer() }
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
            conn.onScreenStateNotice = { [weak self] epoch in
                guard let self else { return }
                let lastRead = snapshots[id]?.state?.epoch ?? conn.lastScreenEpoch
                if epoch != lastRead || snapshots[id]?.state == nil {
                    Task { @MainActor [weak self] in
                        await self?.refresh(connectionId: id)
                    }
                }
            }
            conn.onScreenGrantChanged = { [weak self, weak conn] in
                guard let self, let conn else { return }
                handleConnectionObserved(id: id, conn: conn)
            }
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

    private func pruneRemovedConnections(validIds: Set<String>) {
        for staleId in Array(connectionObservers.keys) where !validIds.contains(staleId) {
            connectionObservers.removeValue(forKey: staleId)
            observedConnections.removeValue(forKey: staleId)
            lastAppliedScreenEpoch.removeValue(forKey: staleId)
            lastOrphanCleanupEpoch.removeValue(forKey: staleId)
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

    private func startMaintenanceLoop() {
        maintenanceTask?.cancel()
        maintenanceTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                guard !Task.isCancelled, let self else { return }
                maintenanceTick()
            }
        }
    }

    func maintenanceTick(now: Date = Date()) {
        var needsWindowRefresh = false
        for (id, recordedAt) in localEndingTimers where now.timeIntervalSince(recordedAt) >= 600 {
            localEndingTimers.removeValue(forKey: id)
            if var snap = snapshots[id] {
                snap.localEnding = nil
                snapshots[id] = snap
            }
        }
        if let toastAt = pendingSoundEndedToastAt, now.timeIntervalSince(toastAt) >= 600 {
            pendingSoundEndedToast = nil
            pendingSoundEndedToastAt = nil
        }
        for (id, startedAt) in stillRunningTimers where now.timeIntervalSince(startedAt) >= 3.0 {
            stillRunningTimers.removeValue(forKey: id)
            if var snap = snapshots[id] {
                snap.stillRunningAppName = nil
                snapshots[id] = snap
                needsWindowRefresh = true
            }
        }
        for (id, startedAt) in couldntPlaySoundTimers where now.timeIntervalSince(startedAt) >= 3.0 {
            couldntPlaySoundTimers.removeValue(forKey: id)
            if var snap = snapshots[id] {
                snap.couldntPlaySound = false
                snapshots[id] = snap
                needsWindowRefresh = true
            }
        }
        let published = frameMailbox.publishedCount
        if published != lastObservedPublishedFrames {
            lastObservedPublishedFrames = published
            displayWake.noteFrameChanged()
        }
        displayWake.evaluate()
        if activeSession != nil || needsWindowRefresh {
            updatePlayWindowAndMenuBar()
        }
        if let pending = pendingTilePress, let conn = wifi.connections[pending.connectionId], conn.state == .idle || conn.state == .stale {
            pendingTilePress = nil
            updatePendingTileState(connectionId: pending.connectionId, appId: nil)
        }
    }

    // MARK: - Viewer identity & media lifecycle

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
}
