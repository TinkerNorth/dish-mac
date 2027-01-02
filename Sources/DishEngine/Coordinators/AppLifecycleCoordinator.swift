// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishKernel

/// Consolidated mutable window/app lifecycle flags on `AppLifecycleCoordinator`.
struct AppLifecycleFlags {
    var lifecycleState = AppLifecycleState()
    var foregroundWindowVisible = false
    var hasWindowAppearanceEvent = false
    var windowMiniaturized = false
    var systemAsleep = false
    var appHidden = false
    var appIsActive = true
}

/// Layer-3 non-`@Observable` coordinator owning app/window/page lifecycle, Spaces
/// occlusion, displays sleep/wake, 300 ms display-metrics debounce via `MainActorTicker`,
/// system sleep/wake/quit, login item refresh, and Settings mutations.
@MainActor
package final class AppLifecycleCoordinator {

    private let runtime: EngineRuntime
    private let settingsStore: SettingsStore
    private let discovery: DiscoveryAndPairingCoordinator
    private let customConnection: CustomConnectionCoordinator
    private let binding: BindingCoordinator
    private let setup: SetupWizardCoordinator
    private let diagnostics: DiagnosticsCoordinator
    private let playInput: PlayInputCoordinator

    var flags = AppLifecycleFlags()
    private var displayMetricsDebounceHandle: (any TickerHandle)?
    var onWindowVisibleChanged: (Bool) -> Void = { _ in }

    init(
        runtime: EngineRuntime,
        settingsStore: SettingsStore,
        discovery: DiscoveryAndPairingCoordinator,
        customConnection: CustomConnectionCoordinator,
        binding: BindingCoordinator,
        setup: SetupWizardCoordinator,
        diagnostics: DiagnosticsCoordinator,
        playInput: PlayInputCoordinator
    ) {
        self.runtime = runtime
        self.settingsStore = settingsStore
        self.discovery = discovery
        self.customConnection = customConnection
        self.binding = binding
        self.setup = setup
        self.diagnostics = diagnostics
        self.playInput = playInput
    }

    // MARK: - Window & Play Lifecycle

    package func windowAppeared() {
        setWindowVisible(true)
    }

    package func windowDisappeared() {
        setWindowVisible(false)
    }

    package func setWindowVisible(_ visible: Bool) {
        flags.hasWindowAppearanceEvent = true
        flags.windowMiniaturized = false
        flags.lifecycleState.mainWindowVisible = visible
        flags.lifecycleState.mainWindowMiniaturized = false
        if flags.foregroundWindowVisible != visible {
            flags.foregroundWindowVisible = visible
            onWindowVisibleChanged(visible)
        }
        syncScreenAppActive()
        syncUiVisibility()
        discovery.syncForegroundDiscovery()
    }

    func setAppHidden(_ hidden: Bool) {
        guard flags.appHidden != hidden else { return }
        flags.appHidden = hidden
        flags.lifecycleState.appHidden = hidden
        syncScreenAppActive()
        syncUiVisibility()
        discovery.syncForegroundDiscovery()
    }

    func setWindowMiniaturized(_ miniaturized: Bool) {
        guard flags.windowMiniaturized != miniaturized else { return }
        flags.windowMiniaturized = miniaturized
        flags.lifecycleState.mainWindowMiniaturized = miniaturized
        syncScreenAppActive()
        syncUiVisibility()
        discovery.syncForegroundDiscovery()
    }

    package func handlePlayWindowClosed() {
        runtime.screen.handlePlayWindowClosed()
        notePlayWindowClosed()
    }

    package func setPlayWindowVisibility(visible: Bool, miniaturized: Bool) {
        if visible, runtime.screen.playWindow.isOpen {
            flags.lifecycleState.playWindowOpen = true
        }
        flags.lifecycleState.playWindowVisible = visible
        flags.lifecycleState.playWindowMiniaturized = miniaturized
        if !visible {
            flags.lifecycleState.playWindowOccluded = false
        }
        syncScreenAppActive()
        syncUiVisibility()
    }

    func notePlayWindowOpened() {
        flags.lifecycleState.playWindowOpen = true
        flags.lifecycleState.playWindowVisible = true
        flags.lifecycleState.playWindowMiniaturized = false
        flags.lifecycleState.playWindowOccluded = false
        syncScreenAppActive()
        syncUiVisibility()
        playInput.syncPlayPadChordMode()
    }

    func notePlayWindowClosed() {
        flags.lifecycleState.playWindowOpen = false
        flags.lifecycleState.playWindowVisible = false
        flags.lifecycleState.playWindowMiniaturized = false
        flags.lifecycleState.playWindowOccluded = false
        syncScreenAppActive()
        syncUiVisibility()
        playInput.syncPlayPadChordMode()
    }

    package func setPlayWindowOcclusion(_ occluded: Bool) {
        guard flags.lifecycleState.playWindowOccluded != occluded else { return }
        flags.lifecycleState.playWindowOccluded = occluded
        syncScreenAppActive()
        syncUiVisibility()
    }

    package func handleDisplaysDidSleep() {
        guard !flags.lifecycleState.displaysAsleep else { return }
        applyPowerFact(.displaysDidSleep)
    }

    package func handleDisplaysDidWake() {
        guard flags.lifecycleState.displaysAsleep else { return }
        applyPowerFact(.displaysDidWake)
    }

    package func updateDisplayMetrics(_ metrics: ScreenDisplayMetrics) {
        let changed = settingsStore.displayMetrics != metrics
        if changed {
            settingsStore.displayMetrics = metrics
            settingsStore.pageFacts.displayMetrics = metrics
        }
        runtime.screen.updateDisplayMetrics(metrics)
        guard changed, runtime.screen.playWindow.isOpen, let activeId = runtime.screen.playWindow.connectionId else { return }
        let quick = runtime.screen.playWindow.quickSettings
        guard quick.resolution == .auto || quick.refresh == .auto || quick.hdr == .auto else { return }
        displayMetricsDebounceHandle?.cancel()
        displayMetricsDebounceHandle = runtime.ticker.scheduleOnce(after: 0.3) { [weak self] in
            guard let self, runtime.screen.playWindow.isOpen, runtime.screen.playWindow.connectionId == activeId else { return }
            Task { @MainActor [weak self] in
                guard let self else { return }
                await runtime.screen.applyLiveQuickSettings(connectionId: activeId, settings: runtime.screen.playWindow.quickSettings)
            }
        }
    }

    func handleDidBecomeActive() {
        flags.appIsActive = true
        flags.lifecycleState.appActive = true
        syncScreenAppActive()
        refreshLoginItemStatus()
        runtime.input.paths.recheckInputMonitoring()
        discovery.recheckLocalNetworkDenialRecovery()
        if runtime.store.onboarding.localNetworkPrimed, !runtime.wifi.localNetworkDenied {
            runtime.wifi.autoReconnectAll()
        }
    }

    func handleDidResignActive() {
        flags.appIsActive = false
        flags.lifecycleState.appActive = false
        syncScreenAppActive()
    }

    func prepareToQuit() {
        runtime.input.stopAllRumbleBeforeQuit()
        runtime.input.processor.zeroAndSendAll()
        runtime.screen.stopAllForQuit()
        runtime.input.paths.releaseClaimsNow()
    }

    func stop() {
        displayMetricsDebounceHandle?.cancel()
        displayMetricsDebounceHandle = nil
    }

    func prepareForSleep() {
        applyPowerFact(.systemWillSleep)
    }

    func resumeAfterWake() {
        applyPowerFact(.systemDidWake)
    }

    private func applyPowerFact(_ fact: HostPowerFact) {
        let decision = decideHostPowerTransition(
            currentSystemAsleep: flags.systemAsleep,
            currentDisplaysAsleep: flags.lifecycleState.displaysAsleep,
            fact: fact
        )
        flags.systemAsleep = decision.systemAsleep
        flags.lifecycleState.systemAsleep = decision.systemAsleep
        flags.lifecycleState.displaysAsleep = decision.displaysAsleep
        syncScreenAppActive()
        syncUiVisibility()
        if decision.endSessionsForSleep {
            runtime.input.stopAllRumble()
            runtime.screen.handleSystemSleep()
            runtime.lidWatch.noteSleep(streaming: runtime.wakePipeline.streamingCount.state > 0)
        }
        if decision.zeroHeldInputs {
            runtime.input.processor.zeroAndSendAll()
        }
        if decision.endSessionsForSleep {
            runtime.wifi.closeSessionsForSleep()
            runtime.moonlight.stopSessionsForSleep()
            runtime.wifi.stopContinuousDiscovery(cancelExplicitScan: true)
            runtime.moonlight.stopContinuousDiscovery(cancelExplicitScan: true)
        }
        if decision.resumeSessionsAfterWake {
            runtime.wifi.resumeAfterWake()
            runtime.moonlight.retrySessions()
            if runtime.store.onboarding.localNetworkPrimed, !runtime.wifi.localNetworkDenied, !runtime.moonlight.localNetworkDenied {
                runtime.wifi.startDiscovery(trigger: .wake)
                runtime.moonlight.startDiscovery()
                discovery.syncForegroundDiscovery()
            }
            runtime.lidWatch.noteWake()
        }
        if fact == .displaysDidSleep || fact == .displaysDidWake {
            playInput.syncPlayPadChordMode()
        }
    }

    func syncSettingsDerivedSlices() {
        let prefs = settingsStore.preferences
        if settingsStore.pageFacts.preferences != prefs {
            settingsStore.pageFacts.preferences = prefs
        }
        if settingsStore.chromeFacts.preferences != prefs {
            settingsStore.chromeFacts.preferences = prefs
        }
    }

    private func syncScreenAppActive() {
        let anyWindowLive = flags.hasWindowAppearanceEvent
            ? flags.lifecycleState.isAnyWindowLive
            : (flags.lifecycleState.isPlayWindowLive || (!flags.appHidden && !flags.windowMiniaturized && !flags.systemAsleep))
        let active = flags.appIsActive && anyWindowLive && !flags.systemAsleep
        runtime.screen.setAppActive(active)
        if !active {
            runtime.screen.cancelPendingTilePress()
        }
        runtime.screen.frameMailbox.setRenderPaused(flags.lifecycleState.shouldPauseMetalRender)
        runtime.screen.setPlayWindowDisplayWakeActive(flags.lifecycleState.shouldHoldDisplayWake)
    }

    private func syncUiVisibility() {
        let hidden = flags.hasWindowAppearanceEvent
            ? !flags.lifecycleState.isAnyWindowLive
            : (!flags.lifecycleState.isPlayWindowLive && (flags.appHidden || flags.windowMiniaturized || flags.systemAsleep))
        if settingsStore.uiAnimationsPaused != hidden {
            settingsStore.uiAnimationsPaused = hidden
        }
        runtime.telemetry.setPaused(hidden)
        runtime.diagnostics.setPaused(hidden)
        runtime.inspector.setPaused(hidden)
        runtime.hub.hostTelemetry.setPaused(hidden)
    }
}

package extension AppLifecycleCoordinator {

    func pageAppeared(_ page: ObservedPage) {
        switch page {
        case .diagnostics: runtime.diagnostics.start()
        case let .inspector(slotId): diagnostics.inspect(slotId: slotId)
        case .settings:
            diagnostics.refreshCrashLogPresence()
            runtime.updates.clock.show()
        case .crashReport: diagnostics.refreshCrashLogPresence()
        case .connections: discovery.setDiscoverySurface(.connections, active: true)
        case .home:
            runtime.telemetry.show()
            discovery.setDiscoverySurface(.home, active: true)
        case .controllers:
            runtime.telemetry.show()
            discovery.setDiscoverySurface(.controllers, active: true)
        case .controller: discovery.setDiscoverySurface(.controllerDetail, active: true)
        case let .editBinding(slotId, preselected):
            binding.openBindingDraft(slotId: slotId, preselectedConnectionId: preselected)
            discovery.setDiscoverySurface(.editBinding, active: true)
        case let .configureBinding(slotId): binding.openBindingDraft(slotId: slotId)
        case let .setup(seedSlotId): setup.startSetup(seed: seedSlotId)
        case let .checkButtons(slotId): runtime.input.paths.beginButtonCheck(slotId: slotId)
        case let .helpSupport(deviceKey): runtime.input.paths.support.begin(deviceKey: deviceKey)
        case .supportReport: diagnostics.openSupportReport()
        }
    }

    func pageDisappeared(_ page: ObservedPage) {
        switch page {
        case .diagnostics: runtime.diagnostics.stop()
        case let .inspector(slotId): diagnostics.leaveInspector(slotId: slotId)
        case .settings: runtime.updates.clock.hide()
        case .crashReport: break
        case .connections:
            discovery.setDiscoverySurface(.connections, active: false)
            customConnection.cancelCustomConnection()
        case .home:
            runtime.telemetry.hide()
            discovery.setDiscoverySurface(.home, active: false)
        case .controllers:
            runtime.telemetry.hide()
            discovery.setDiscoverySurface(.controllers, active: false)
        case .controller: discovery.setDiscoverySurface(.controllerDetail, active: false)
        case .editBinding:
            binding.closeBindingDraft(force: true)
            discovery.setDiscoverySurface(.editBinding, active: false)
        case .configureBinding: binding.closeBindingDraft()
        case .setup: setup.endSetup()
        case .checkButtons: runtime.input.paths.buttonCheck.end()
        case .helpSupport: runtime.input.paths.support.end()
        case .supportReport: runtime.diagnostics.stop()
        }
    }

    func pauseEditBindingDiscovery() {
        discovery.setDiscoverySurface(.editBinding, active: false)
    }

    func refreshLoginItemStatus() {
        let current = runtime.loginItem.status
        if settingsStore.preferences.loginItemStatus != current {
            settingsStore.preferences.loginItemStatus = current
            syncSettingsDerivedSlices()
        }
    }

    func applySettingsMutation(_ mutation: SettingsMutation) {
        switch mutation {
        case let .deviceName(name):
            runtime.prefs.device.setDeviceName(name)
            runtime.wifi.deviceName = runtime.prefs.device.state
        case let .textSize(size): runtime.prefs.textSize.setTextSize(size)
        case let .themeMode(mode): runtime.prefs.theme.setMode(mode)
        case let .rumbleForwarded(on): runtime.prefs.settings.rumbleEnabled = on
        case let .touchpadForwarded(on): runtime.prefs.settings.touchpadEnabled = on
        case let .motionForwarded(on): runtime.prefs.settings.motionEnabled = on
        case let .lightbarMode(mode): runtime.prefs.settings.lightbarMode = mode
        case let .runInBackground(on): runtime.prefs.background.setRunInBackground(on)
        case let .showInMenuBar(on): runtime.prefs.menuBar.setShowInMenuBar(on)
        case let .launchAtLogin(enabled):
            settingsStore.preferences.loginItemStatus = runtime.loginItem.setEnabled(enabled)
            syncSettingsDerivedSlices()
        case let .keepAwakeMode(mode): runtime.prefs.keepAwake.setMode(mode)
        case let .idleTimeoutMinutes(minutes): runtime.prefs.keepAwake.setIdleTimeoutMinutes(minutes)
        case let .keepDisplayAwake(on): runtime.prefs.keepAwake.setKeepDisplayAwake(on)
        case let .crashReportsShared(on): runtime.crashReporting.setEnabled(on)
        case let .updateChecksEnabled(on): runtime.prefs.updates.setChecksEnabled(on)
        case let .controllerUpdatesEnabled(on): diagnostics.setControllerUpdatesEnabled(on)
        case let .globalStreamSettings(next): runtime.prefs.globalStream.setSettings(next)
        case .resetGlobalStreamSettings: runtime.prefs.globalStream.resetToDefault()
        case .checkForUpdatesNow: runtime.updates.checkNow()
        case .skipAvailableUpdate: runtime.updates.skipAvailableVersion()
        case .checkControllerUpdatesNow: diagnostics.checkControllerUpdatesNow()
        }
    }
}
