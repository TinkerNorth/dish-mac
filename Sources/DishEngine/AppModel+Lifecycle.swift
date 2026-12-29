// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Combine
import DishCore
import Foundation

/// Narrow per-PC health record stripped of 1 Hz telemetry (`latencyMs`,
/// `retryInSeconds`) so background services and the menu-bar icon leaf never
/// invalidate during steady streaming (D-82).
package struct LiveConnectionHealth: Equatable, Sendable {
    package let id: String
    package let name: String
    package let live: LinkState
    package let boundSlotIds: [String]

    package init(id: String, name: String, live: LinkState, boundSlotIds: [String]) {
        self.id = id
        self.name = name
        self.live = live
        self.boundSlotIds = boundSlotIds
    }

    package init(_ summary: ConnectionSummary) {
        id = summary.id
        name = summary.name.isEmpty ? summary.address : summary.name
        live = summary.live
        boundSlotIds = summary.boundSlotIds
    }
}

/// Narrow update health slice stripped of non-alert/badge fields.
package struct LiveUpdateHealth: Equatable, Sendable {
    package let phase: UpdatePhase
    package let required: Bool
    package let availableVersion: String

    package init(phase: UpdatePhase = .idle, required: Bool = false, availableVersion: String = "") {
        self.phase = phase
        self.required = required
        self.availableVersion = availableVersion
    }

    package init(_ status: UpdateStatus) {
        phase = status.phase
        required = status.required
        availableVersion = status.availableVersion
    }
}

/// Live health snapshot observed by app-level background services (Dock badge,
/// system notifications) and the menu-bar icon leaf without 1 Hz RTT churn (D-82).
package struct LiveHealthSnapshot: Equatable, Sendable {
    package let windowVisible: Bool
    package let connections: [LiveConnectionHealth]
    package let boundConnectionIds: Set<String>
    package let update: LiveUpdateHealth

    package init(
        windowVisible: Bool = false,
        connections: [LiveConnectionHealth] = [],
        boundConnectionIds: Set<String> = [],
        update: LiveUpdateHealth = LiveUpdateHealth()
    ) {
        self.windowVisible = windowVisible
        self.connections = connections
        self.boundConnectionIds = boundConnectionIds
        self.update = update
    }

    package init(
        windowVisible: Bool,
        connections: [ConnectionSummary],
        slots: [ControllerSlot],
        update: UpdateStatus
    ) {
        self.windowVisible = windowVisible
        self.connections = connections.map(LiveConnectionHealth.init)
        boundConnectionIds = Set(slots.compactMap(\.boundConnectionId))
        self.update = LiveUpdateHealth(update)
    }
}

/// Foreground screens that govern continuous LAN discovery policy (D-83).
package enum DiscoverySurface: Hashable {
    case home
    case controllers
    case controllerDetail
    case editBinding
    case connections
    case setupInput
    case setupDestination
}

/// The host's sleep and wake, as the desktops handle suspend and resume:
/// sleep releases every held input and closes every session cleanly, wake
/// reopens them and scans again, since a laptop may wake on another network.
/// Quitting gives back every pad Dish reconfigured.
package extension AppModel {
    /// Fires once on the wake after the lid closed on a stream, for the app to word.
    var lidPausedStreaming: AnyPublisher<Void, Never> {
        lidWatch.lidPausedStreaming.eraseToAnyPublisher()
    }

    /// Publishes controller slot snapshots for cold-launch deep-link hydration.
    var slotsPublisher: AnyPublisher<[ControllerSlot], Never> {
        slotsSubject.eraseToAnyPublisher()
    }

    /// Emits whenever narrow latency-stripped health state changes (D-82).
    var liveHealthPublisher: AnyPublisher<LiveHealthSnapshot, Never> {
        Publishers.CombineLatest4(
            windowVisibleSubject,
            hub.connectionsPublisher,
            slotsSubject,
            updates.statePublisher
        )
        .map { LiveHealthSnapshot(windowVisible: $0, connections: $1, slots: $2, update: $3) }
        .removeDuplicates()
        .eraseToAnyPublisher()
    }

    internal func observeLiveHealth() {
        liveHealthPublisher
            .sink { [weak self] next in
                guard let self, next != liveHealth else { return }
                liveHealth = next
            }
            .store(in: &cancellables)
    }

    func windowAppeared() {
        setWindowVisible(true)
    }

    func windowDisappeared() {
        setWindowVisible(false)
    }

    func setWindowVisible(_ visible: Bool) {
        hasWindowAppearanceEvent = true
        windowMiniaturized = false
        lifecycleState.mainWindowVisible = visible
        lifecycleState.mainWindowMiniaturized = false
        if foregroundWindowVisible != visible {
            foregroundWindowVisible = visible
            windowVisibleSubject.send(visible)
        }
        syncScreenAppActive()
        syncUiVisibility()
        syncForegroundDiscovery()
    }

    internal func setAppHidden(_ hidden: Bool) {
        guard appHidden != hidden else { return }
        appHidden = hidden
        lifecycleState.appHidden = hidden
        syncScreenAppActive()
        syncUiVisibility()
        syncForegroundDiscovery()
    }

    internal func setWindowMiniaturized(_ miniaturized: Bool) {
        guard windowMiniaturized != miniaturized else { return }
        windowMiniaturized = miniaturized
        lifecycleState.mainWindowMiniaturized = miniaturized
        syncScreenAppActive()
        syncUiVisibility()
        syncForegroundDiscovery()
    }

    func handlePlayWindowClosed() {
        screen.handlePlayWindowClosed()
        notePlayWindowClosed()
    }

    func setPlayWindowVisibility(visible: Bool, miniaturized: Bool) {
        if visible, screen.playWindow.isOpen {
            lifecycleState.playWindowOpen = true
        }
        lifecycleState.playWindowVisible = visible
        lifecycleState.playWindowMiniaturized = miniaturized
        if !visible {
            lifecycleState.playWindowOccluded = false
        }
        syncScreenAppActive()
        syncUiVisibility()
    }

    internal func notePlayWindowOpened() {
        lifecycleState.playWindowOpen = true
        lifecycleState.playWindowVisible = true
        lifecycleState.playWindowMiniaturized = false
        lifecycleState.playWindowOccluded = false
        syncScreenAppActive()
        syncUiVisibility()
        syncPlayPadChordMode()
    }

    internal func notePlayWindowClosed() {
        lifecycleState.playWindowOpen = false
        lifecycleState.playWindowVisible = false
        lifecycleState.playWindowMiniaturized = false
        lifecycleState.playWindowOccluded = false
        syncScreenAppActive()
        syncUiVisibility()
        syncPlayPadChordMode()
    }

    /// Updates Spaces occlusion state for the Play window (`APP-EDGE-26`): pauses Metal
    /// presentation and releases display-sleep assertion while keeping audio + network live.
    func setPlayWindowOcclusion(_ occluded: Bool) {
        guard lifecycleState.playWindowOccluded != occluded else { return }
        lifecycleState.playWindowOccluded = occluded
        syncScreenAppActive()
        syncUiVisibility()
    }

    /// Pauses Metal presentation, releases display wake, and zeroes held controls while
    /// keeping active audio + control sockets alive when the Mac's displays sleep (`APP-EDGE-28`).
    func handleDisplaysDidSleep() {
        guard !lifecycleState.displaysAsleep else { return }
        lifecycleState.displaysAsleep = true
        syncScreenAppActive()
        syncUiVisibility()
        input.processor.zeroAndSendAll()
        syncPlayPadChordMode()
    }

    /// Resumes Metal presentation and input forwarding when displays wake (`APP-EDGE-28`).
    func handleDisplaysDidWake() {
        guard lifecycleState.displaysAsleep else { return }
        lifecycleState.displaysAsleep = false
        syncScreenAppActive()
        syncUiVisibility()
        syncPlayPadChordMode()
    }

    internal func syncPlayLifecycleEffects() {
        screen.frameMailbox.setRenderPaused(lifecycleState.shouldPauseMetalRender)
        screen.setPlayWindowDisplayWakeActive(lifecycleState.shouldHoldDisplayWake)
    }

    internal func syncScreenAppActive() {
        let anyWindowLive = hasWindowAppearanceEvent
            ? lifecycleState.isAnyWindowLive
            : (lifecycleState.isPlayWindowLive || (!appHidden && !windowMiniaturized && !systemAsleep))
        let active = appIsActive && anyWindowLive && !systemAsleep
        screen.setAppActive(active)
        if !active {
            screen.cancelPendingTilePress()
        }
        syncPlayLifecycleEffects()
    }

    internal func syncUiVisibility() {
        let hidden = hasWindowAppearanceEvent
            ? !lifecycleState.isAnyWindowLive
            : (!lifecycleState.isPlayWindowLive && (appHidden || windowMiniaturized || systemAsleep))
        if uiAnimationsPaused != hidden {
            uiAnimationsPaused = hidden
        }
        telemetry.setPaused(hidden)
        diagnostics.setPaused(hidden)
        inspector.setPaused(hidden)
        hub.hostTelemetry.setPaused(hidden)
    }

    internal var canRunForegroundDiscovery: Bool {
        guard foregroundWindowVisible,
              !windowMiniaturized,
              !systemAsleep,
              !appHidden,
              connectionsFacts.localNetworkPrimed,
              !wifi.localNetworkDenied,
              !moonlight.localNetworkDenied else
        {
            return false
        }
        let allowWhileStreaming = activeDiscoverySurfaces.contains(.connections)
            || activeDiscoverySurfaces.contains(.editBinding)
            || activeDiscoverySurfaces.contains(.setupDestination)
        if streamingCount.state > 0, !allowWhileStreaming {
            return false
        }
        return true
    }

    internal func syncForegroundDiscovery() {
        if canRunForegroundDiscovery {
            wifi.startContinuousDiscovery()
            moonlight.startContinuousDiscovery()
        } else {
            wifi.stopContinuousDiscovery()
            moonlight.stopContinuousDiscovery()
        }
    }

    internal func setDiscoverySurface(_ surface: DiscoverySurface, active: Bool) {
        if active {
            activeDiscoverySurfaces.insert(surface)
        } else {
            activeDiscoverySurfaces.remove(surface)
        }
        syncForegroundDiscovery()
    }

    internal func observeDiscoveryLifecycle() {
        hub.discoveredConnectionsPublisher
            .sink { [weak self] rows in
                guard let self, discoveredConnections != rows else { return }
                discoveredConnections = rows
            }
            .store(in: &cancellables)
        streamingCount.statePublisher
            .sink { [weak self] count in
                self?.input.setStreamingActive(count > 0)
                self?.syncForegroundDiscovery()
            }
            .store(in: &cancellables)
        wifi.localNetworkDeniedPublisher
            .sink { [weak self] _ in self?.syncForegroundDiscovery() }
            .store(in: &cancellables)
        moonlight.localNetworkDeniedPublisher
            .sink { [weak self] _ in self?.syncForegroundDiscovery() }
            .store(in: &cancellables)
    }

    internal func installLifecycleHandling(_ lifecycle: LifecycleSignals) {
        lifecycle.willSleep
            .sink { [weak self] in self?.prepareForSleep() }
            .store(in: &cancellables)
        lifecycle.didWake
            .sink { [weak self] in self?.resumeAfterWake() }
            .store(in: &cancellables)
        lifecycle.willTerminate
            .sink { [weak self] in self?.prepareToQuit() }
            .store(in: &cancellables)
        lifecycle.didHide
            .sink { [weak self] in self?.setAppHidden(true) }
            .store(in: &cancellables)
        lifecycle.didUnhide
            .sink { [weak self] in self?.setAppHidden(false) }
            .store(in: &cancellables)
        lifecycle.didBecomeActive
            .sink { [weak self] in self?.handleDidBecomeActive() }
            .store(in: &cancellables)
        lifecycle.didResignActive
            .sink { [weak self] in self?.handleDidResignActive() }
            .store(in: &cancellables)
        lifecycle.didMiniaturize
            .sink { [weak self] in self?.setWindowMiniaturized(true) }
            .store(in: &cancellables)
        lifecycle.didDeminiaturize
            .sink { [weak self] in self?.setWindowMiniaturized(false) }
            .store(in: &cancellables)
        lifecycle.screensDidSleep
            .sink { [weak self] in self?.handleDisplaysDidSleep() }
            .store(in: &cancellables)
        lifecycle.screensDidWake
            .sink { [weak self] in self?.handleDisplaysDidWake() }
            .store(in: &cancellables)
    }

    internal func handleDidBecomeActive() {
        appIsActive = true
        lifecycleState.appActive = true
        syncScreenAppActive()
        refreshLoginItemStatus()
        input.paths.recheckInputMonitoring()
        recheckLocalNetworkDenialRecovery()
        if connectionsFacts.localNetworkPrimed, !wifi.localNetworkDenied {
            wifi.autoReconnectAll()
        }
    }

    internal func handleDidResignActive() {
        appIsActive = false
        lifecycleState.appActive = false
        syncScreenAppActive()
    }

    private func recheckLocalNetworkDenialRecovery() {
        guard connectionsFacts.localNetworkPrimed,
              wifi.localNetworkDenied || moonlight.localNetworkDenied else
        {
            return
        }
        let checkWifi = wifi.localNetworkDenied
        let checkMoonlight = moonlight.localNetworkDenied
        localNetworkRecheckTask?.cancel()
        localNetworkRecheckTask = Task { @MainActor [weak self] in
            guard let self else { return }
            let wifiStillDenied = await wifi.discovery.checkDenied()
            guard !Task.isCancelled else { return }
            let moonOutcome: BonjourScan.Outcome? = checkMoonlight && !wifiStillDenied
                ? await moonlight.discoverOutcome()
                : nil
            guard !Task.isCancelled else { return }
            var recovered = false
            if checkWifi, !wifiStillDenied {
                wifi.clearLocalNetworkDenied()
                wifi.autoReconnectAll()
                recovered = true
            }
            if checkMoonlight, !wifiStillDenied, let moonOutcome, !moonOutcome.localNetworkDenied {
                moonlight.setLocalNetworkDenied(false)
                moonlight.retrySessions()
                recovered = true
            }
            if recovered {
                syncForegroundDiscovery()
                if canRunForegroundDiscovery {
                    wifi.startDiscovery(trigger: .wake)
                    moonlight.startDiscovery()
                }
            }
            localNetworkRecheckTask = nil
        }
    }

    /// The 2015 Steam Controller's quiet settings outlive Dish until the pad
    /// reboots, so its keyboard and mouse are restored before the process ends.
    /// Active Play picture and PC sound stop cleanly on quit (D-94).
    internal func prepareToQuit() {
        screen.stopAllForQuit()
        input.paths.releaseClaimsNow()
    }

    /// The lid and the stream are read before anything closes; the released
    /// reports leave on the sessions before they go.
    internal func prepareForSleep() {
        systemAsleep = true
        lifecycleState.systemAsleep = true
        syncScreenAppActive()
        syncUiVisibility()
        screen.handleSystemSleep()
        let streaming = streamingCount.state > 0
        lidWatch.noteSleep(streaming: streaming)
        input.processor.zeroAndSendAll()
        wifi.closeSessionsForSleep()
        moonlight.stopSessionsForSleep()
        wifi.stopContinuousDiscovery(cancelExplicitScan: true)
        moonlight.stopContinuousDiscovery(cancelExplicitScan: true)
    }

    internal func resumeAfterWake() {
        systemAsleep = false
        lifecycleState.systemAsleep = false
        lifecycleState.displaysAsleep = false
        syncScreenAppActive()
        syncUiVisibility()
        wifi.resumeAfterWake()
        moonlight.retrySessions()
        if connectionsFacts.localNetworkPrimed, !wifi.localNetworkDenied, !moonlight.localNetworkDenied {
            wifi.startDiscovery(trigger: .wake)
            moonlight.startDiscovery()
            syncForegroundDiscovery()
        }
        lidWatch.noteWake()
    }
}
