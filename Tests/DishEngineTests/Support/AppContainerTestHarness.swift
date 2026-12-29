// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishKernel
import Foundation
@testable import DishCore
@testable import DishEngine

/// Test-only compatibility accessors on `AppContainer` so the legacy `AppModel*`
/// integration suites exercise the real `AppContainer`, 11 Layer-3 coordinators,
/// and 6 `@Observable` UI stores without polluting production `Sources/`.
@MainActor
extension AppContainer {

    // MARK: - Runtime & store readbacks

    var store: ConnectionStore {
        runtime.store
    }

    var streamingCount: Composer<Int> {
        runtime.wakePipeline.streamingCount
    }

    var wifi: WifiConnectionManager {
        runtime.wifi
    }

    var hub: ConnectionHub {
        runtime.hub
    }

    var input: GameControllerInput {
        runtime.input
    }

    var audio: AudioPipeline {
        runtime.audio
    }

    var screen: ScreenCoordinator {
        runtime.screen
    }

    var routing: InputRouting {
        runtime.routing
    }

    var inspector: InputInspector {
        runtime.inspector
    }

    var diagnosticsLog: DiagnosticsLogStore {
        runtime.diagnosticsLog
    }

    var reportPreparation: ReportPreparationSource {
        runtime.reportPreparation
    }

    var crashReporting: CrashReportingController {
        runtime.crashReporting
    }

    var slotPreferences: SlotPreferenceStore {
        runtime.prefs.slots
    }

    var deadzonePreferences: DeadzonePreferenceStore {
        runtime.prefs.deadzones
    }

    var updatePreferences: UpdatePreferenceStore {
        runtime.prefs.updates
    }

    var keepAwake: KeepAwakePreferenceStore {
        runtime.prefs.keepAwake
    }

    var theme: ThemePreferenceStore {
        runtime.prefs.theme
    }

    var slots: [ControllerSlot] {
        controllers.slots
    }

    var offlineSlots: [ControllerSlot] {
        controllers.offlineSlots
    }

    var bindingPageFacts: BindingPageFacts {
        controllers.bindingPageFacts
    }

    var directOfferFacts: [DirectOffer] {
        controllers.gridFacts.directOffers
    }

    var inputPathGridFacts: [String: SlotInputPath] {
        controllers.gridFacts.inputPaths
    }

    var discoveredConnections: [ConnectionSummary] {
        connections.discoveredConnections
    }

    var connectionsFacts: ConnectionsFacts {
        connections.facts
    }

    var canScanLocalNetwork: Bool {
        connections.canScanLocalNetwork
    }

    var canTriggerBackgroundScan: Bool {
        connections.canTriggerBackgroundScan
    }

    var pairingAttempts: [String: PairingAttempt] {
        connections.pairing.attempts
    }

    var openPairing: OpenPairing? {
        connections.pairing.openPairing
    }

    var pairingTarget: DiscoveredServer? {
        connections.pairing.pairingTarget
    }

    var moonlightPin: MoonlightPinPrompt? {
        connections.pairing.moonlightPin
    }

    var customConnectionSheet: CustomConnectionSheetState {
        connections.pairing.customConnectionSheet
    }

    var wakingConnectionIds: Set<String> {
        connections.wake.wakingIds
    }

    var screenSnapshots: [String: PcScreenSnapshot] {
        playSession.snapshots
    }

    var playWindowFacts: PlayWindowFacts {
        playSession.window
    }

    var playTelemetryHudEnabled: Bool {
        playSession.telemetryHudEnabled
    }

    var uiAnimationsPaused: Bool {
        settings.uiAnimationsPaused
    }

    // MARK: - Coordinator state inspection

    var lastFailure: ConnectionFailure? {
        observerBridge.handlers.lastFailure
    }

    var canRunForegroundDiscovery: Bool {
        coordinators.discovery.canRunForegroundDiscovery
    }

    var lifecycleState: AppLifecycleState {
        coordinators.lifecycle.flags.lifecycleState
    }

    var playInputRouter: PlayInputRouter {
        coordinators.playInput.playInputRouter
    }

    var customConnectionTask: Task<CustomConnectionOutcome, Never>? {
        coordinators.customConnection.customConnectionTask
    }

    var applyResendTask: Task<Void, Never>? {
        coordinators.binding.state.applyResendTask
    }

    var lastUsedEmulateTypes: [SlotKey: Int] {
        coordinators.binding.state.lastUsedEmulateTypes
    }

    var wakeTasks: [String: Task<Void, Never>] {
        coordinators.wakeOnLan.wakeTasks
    }

    var pendingWakeAppByConnection: [String: String] {
        coordinators.wakeOnLan.pendingWakeAppByConnection
    }

    var cachedPlaySink: (any PlayInputSink)? {
        get { coordinators.playInput.cachedPlaySink }
        set { coordinators.playInput.cachedPlaySink = newValue }
    }

    var shellFacts: ShellFacts {
        var facts = ShellFacts()
        facts.wake = settings.chromeFacts.wake
        facts.update = settings.chromeFacts.update
        facts.updateClock = settings.pageFacts.updateClock
        facts.preferences = settings.preferences
        facts.crashLogPresent = diagnostics.crashReportFacts.crashLogPresent
        facts.crashLogText = diagnostics.crashReportFacts.crashLogText
        facts.diagnostics = diagnostics.snapshot
        facts.diagnosticsEvents = diagnostics.events
        facts.inspection = diagnostics.inspectorPageFacts.inspection
        facts.connections = connections.facts
        facts.forwarding = controllers.gridFacts.forwarding
        facts.deadzones = controllers.detail.deadzones
        facts.telemetry = diagnostics.telemetryFacts
        facts.binding = controllers.bindingFacts
        facts.setup = connections.setupPageFacts.setup
        facts.controllerRegistering = settings.chromeFacts.controllerRegistering
        facts.inputPaths = controllers.detail.inputPaths
        facts.directOffers = controllers.gridFacts.directOffers
        facts.buttonCheck = diagnostics.buttonCheckFacts
        facts.supportCapture = diagnostics.supportCaptureFacts
        facts.controllerDb = diagnostics.controllerDbFacts
        facts.outcomes = diagnostics.inspectorPageFacts.outcomes
        facts.benchRuns = diagnostics.inspectorPageFacts.benchRuns
        facts.reportPreparation = diagnostics.supportReportFacts.reportPreparation
        return facts
    }
}

@MainActor
extension ScreenCoordinator {
    var isAppActive: Bool {
        driver.audioRoute.isAppActive
    }

    var pendingTilePress: (connectionId: String, appId: String)? {
        get { driver.state.pendingTilePress }
        set { driver.state.pendingTilePress = newValue }
    }

    func armSoundOffBanner(for id: String, now: Date) {
        driver.closeAndWatch.armSoundOffBanner(for: id, now: now, snapshots: &snapshots)
        hostBridge.didUpdateScreenState(self)
    }

    func deliverSoundEndedToast(_ message: SoundEndedMessage) {
        driver.audioRoute.deliverSoundEndedToast(message) { [weak self] msg in
            self?.hostBridge.handleScreenEvent(.soundEndedToast(msg))
        }
        driver.syncPublishedOutputs()
    }
}
