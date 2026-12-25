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
    @ObservationIgnored var displayMetricsProvider: () -> (width: Int, height: Int, refreshHz: Int)
    @ObservationIgnored let audioPlayerFactory: () -> ScreenAudioPlayer
    @ObservationIgnored var onSoundEndedToast: ((SoundEndedMessage) -> Void)?
    @ObservationIgnored var onOpenPlayWindow: (() -> Void)?
    @ObservationIgnored var onClosePlayWindow: (() -> Void)?

    // Viewer identity (in-memory only: viewerSalt is NEVER persisted or logged).
    @ObservationIgnored var viewerSocket: MediaUdpSocket?
    @ObservationIgnored var viewerSalt: Data?
    @ObservationIgnored var viewerTagHex: String?
    @ObservationIgnored var openedStreamIds: Set<UInt32> = []

    // Active media session & single-PC tracking.
    @ObservationIgnored var activeSession: ScreenMediaSession?
    @ObservationIgnored var activeMediaConnectionId: String?
    @ObservationIgnored var pausedSoundConnectionId: String?
    @ObservationIgnored var writeInFlightIds: Set<String> = []
    @ObservationIgnored var pendingTilePress: (connectionId: String, appId: String)?
    @ObservationIgnored var localEndingTimers: [String: Date] = [:]
    @ObservationIgnored var closingStartedAt: [String: (appId: String, appName: String, at: Date)] = [:]
    @ObservationIgnored var lastNotifiedEndedEpoch: [String: UInt32] = [:]
    @ObservationIgnored var targetsPollTask: Task<Void, Never>?
    @ObservationIgnored var targetsPollConnectionId: String?
    @ObservationIgnored var maintenanceTask: Task<Void, Never>?
    @ObservationIgnored var isAppActive = true
    @ObservationIgnored var cancellables = Set<AnyCancellable>()

    init(
        wifi: WifiConnectionManager,
        displayWake: ScreenDisplayWakeController = ScreenDisplayWakeController(),
        nowPlaying: any ScreenNowPlayingGateway = SystemScreenNowPlayingGateway(),
        nowPlayingTitleProvider: @escaping () -> String = { "PC sound" },
        displayMetricsProvider: @escaping () -> (width: Int, height: Int, refreshHz: Int) = { (1920, 1080, 60) },
        audioPlayerFactory: @escaping () -> ScreenAudioPlayer = { ScreenAudioPlayer() }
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
    }

    /// Tear down all background tasks, media sessions, display wake, and Now Playing.
    func stop() {
        maintenanceTask?.cancel()
        maintenanceTask = nil
        targetsPollTask?.cancel()
        targetsPollTask = nil
        stopMediaSession(closeSocket: true)
        displayWake.release()
        nowPlaying.update(state: .inactive, onPlay: {}, onPause: {})
    }

    /// The viewer tag currently held in memory by this process (for `ScreenDecisions`).
    package var heldViewerTagHex: String? {
        viewerTagHex
    }

    // MARK: - Connection wiring

    private func wireConnections(_ pool: [String: WifiConnection]) {
        for (id, conn) in pool {
            syncAccess(for: id, conn: conn)
            conn.onScreenStateNotice = { [weak self] epoch in
                guard let self else { return }
                let lastRead = snapshots[id]?.state?.epoch ?? conn.lastScreenEpoch
                if epoch != lastRead || snapshots[id]?.state == nil {
                    Task { @MainActor [weak self] in
                        await self?.refresh(connectionId: id)
                    }
                }
            }
            conn.onScreenGrantChanged = { [weak self] in
                guard let self else { return }
                syncAccess(for: id, conn: conn)
                handleGrantOrLinkChange(connectionId: id, conn: conn)
            }
        }
        // Prune removed connections cleanly.
        let validIds = Set(pool.keys)
        for staleId in snapshots.keys where !validIds.contains(staleId) {
            snapshots.removeValue(forKey: staleId)
            if activeMediaConnectionId == staleId {
                stopMediaSession(closeSocket: false)
                updatePlayWindowAndMenuBar()
            }
        }
        refreshRememberedGrants()
    }

    func syncAccess(for id: String, conn: WifiConnection) {
        var snap = snapshots[id] ?? PcScreenSnapshot(connectionId: id)
        snap.access = conn.screenAccess
        snapshots[id] = snap
    }

    private func handleGrantOrLinkChange(connectionId id: String, conn: WifiConnection) {
        if conn.screenAccess.screenGranted, conn.state == .live {
            Task { @MainActor [weak self] in
                guard let self else { return }
                await refresh(connectionId: id)
                if let pending = pendingTilePress, pending.connectionId == id {
                    pendingTilePress = nil
                    updatePendingTileState(connectionId: id, appId: nil)
                    await playApp(connectionId: id, appId: pending.appId)
                }
            }
        } else if !conn.screenAccess.screenGranted {
            if activeMediaConnectionId == id {
                stopMediaSession(closeSocket: false)
                closePlayWindowUI()
            }
            if let pending = pendingTilePress, pending.connectionId == id {
                pendingTilePress = nil
                updatePendingTileState(connectionId: id, appId: nil)
            }
        }
        updatePlayWindowAndMenuBar()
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

    func maintenanceTick() {
        let now = Date()
        // Expire 10-minute local endings.
        for (id, recordedAt) in localEndingTimers where now.timeIntervalSince(recordedAt) >= 600 {
            localEndingTimers.removeValue(forKey: id)
            if var snap = snapshots[id] {
                snap.localEnding = nil
                snapshots[id] = snap
            }
        }
        // Check 10 s close timeout -> surface "Still running" when closing flag cleared while app runs.
        for (id, info) in closingStartedAt {
            if let app = snapshots[id]?.state?.apps.first(where: { $0.id == info.appId }),
               app.running,
               !app.closing,
               now.timeIntervalSince(info.at) >= 1.0
            {
                closingStartedAt.removeValue(forKey: id)
                if var snap = snapshots[id] {
                    snap.closingAppId = nil
                    snap.stillRunningAppName = info.appName
                    snapshots[id] = snap
                }
            }
        }
        // Refresh live telemetry for Play window & evaluate 10-minute still-picture wake lapse.
        displayWake.evaluate()
        if activeSession != nil {
            updatePlayWindowAndMenuBar()
        }
        // Re-check pending tile press if connection failed to come up.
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
            refreshHz: metrics.refreshHz
        )
    }

    func stopMediaSession(closeSocket: Bool) {
        activeSession?.stop()
        activeSession = nil
        activeMediaConnectionId = nil
        displayWake.setReceivingPicture(false)
        if closeSocket {
            viewerSocket?.close()
            viewerSocket = nil
            viewerSalt = nil
            viewerTagHex = nil
            openedStreamIds.removeAll()
        }
    }
}
