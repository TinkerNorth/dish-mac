// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishKernel

/// Grouped core engine subsystems owned by `EngineRuntime`.
@MainActor
struct CoreSubsystems {
    let store: ConnectionStore
    let wifi: WifiConnectionManager
    let moonlight: MoonlightConnectionManager
    let hub: ConnectionHub
    let input: GameControllerInput
    let prefs: AppPreferenceStores
    let controllerDb: ControllerDbSource
    let wakePipeline: WakePipeline
    let audio: AudioPipeline
    let screen: ScreenCoordinator
    let screenBridge: ClosureScreenHostBridge
}

/// Grouped diagnostics & inspector subsystems owned by `EngineRuntime`.
@MainActor
struct DiagnosticsSubsystems {
    let updates: UpdateChecker
    let diagnostics: DiagnosticsSource
    let diagnosticsLog: DiagnosticsLogStore
    let recorder: DiagnosticsRecorder
    let crashLog: CrashLog
    let crashReporting: CrashReportingController
    let inspector: InputInspector
    let outcomes: PadOutcomesStore
    let bench: FeedbackBenchRunner
    let reportPreparation: ReportPreparationSource
}

/// Grouped routing & runtime-tracking subsystems owned by `EngineRuntime`.
@MainActor
struct RoutingSubsystems {
    let telemetry: TelemetrySource
    let bindingWatch: BindingApplyWatch
    let gate: ForwardingGate
    let routing: InputRouting
    let returnPaths: ReturnPathRouter
    let moonlightFeedback: MoonlightFeedbackRouter
    let lidWatch: LidWatch
    let libraryMetadataStore: LibraryMetadataStore
}

/// Grouped injectable host & timing ports owned by `EngineRuntime`.
@MainActor
struct EnvironmentPorts {
    let machine: HostMachine
    let appVersion: String
    let loginItem: any LoginItemGateway
    let hardwareCaps: any HardwareCapabilitiesProviding
    let audioOutputInfo: any AudioOutputInfoProviding
    let wakeSender: any WakePacketSending
    let clock: any ClockPort
    let ticker: any MainActorTicker
}

/// Immutable bundle of the 6 thin UI stores owned by `AppContainer`.
@MainActor
struct DishStoreSet {
    let playSession = PlaySessionStore()
    let connections = ConnectionsStore()
    let controllers = ControllersStore()
    let library = LibraryStore()
    let settings = SettingsStore()
    let diagnostics = DiagnosticsStore()

    func attach(to container: AppContainer) {
        playSession.container = container
        connections.container = container
        controllers.container = container
        library.container = container
        settings.container = container
        diagnostics.container = container
    }
}

/// Immutable runtime dependency bundle owned by `AppContainer`.
@MainActor
struct EngineRuntime {
    let core: CoreSubsystems
    let diag: DiagnosticsSubsystems
    let routes: RoutingSubsystems
    let env: EnvironmentPorts

    var store: ConnectionStore {
        core.store
    }

    var wifi: WifiConnectionManager {
        core.wifi
    }

    var moonlight: MoonlightConnectionManager {
        core.moonlight
    }

    var hub: ConnectionHub {
        core.hub
    }

    var input: GameControllerInput {
        core.input
    }

    var prefs: AppPreferenceStores {
        core.prefs
    }

    var controllerDb: ControllerDbSource {
        core.controllerDb
    }

    var wakePipeline: WakePipeline {
        core.wakePipeline
    }

    var audio: AudioPipeline {
        core.audio
    }

    var screen: ScreenCoordinator {
        core.screen
    }

    var screenBridge: ClosureScreenHostBridge {
        core.screenBridge
    }

    var updates: UpdateChecker {
        diag.updates
    }

    var diagnostics: DiagnosticsSource {
        diag.diagnostics
    }

    var diagnosticsLog: DiagnosticsLogStore {
        diag.diagnosticsLog
    }

    var recorder: DiagnosticsRecorder {
        diag.recorder
    }

    var crashLog: CrashLog {
        diag.crashLog
    }

    var crashReporting: CrashReportingController {
        diag.crashReporting
    }

    var inspector: InputInspector {
        diag.inspector
    }

    var outcomes: PadOutcomesStore {
        diag.outcomes
    }

    var bench: FeedbackBenchRunner {
        diag.bench
    }

    var reportPreparation: ReportPreparationSource {
        diag.reportPreparation
    }

    var telemetry: TelemetrySource {
        routes.telemetry
    }

    var bindingWatch: BindingApplyWatch {
        routes.bindingWatch
    }

    var gate: ForwardingGate {
        routes.gate
    }

    var routing: InputRouting {
        routes.routing
    }

    var returnPaths: ReturnPathRouter {
        routes.returnPaths
    }

    var moonlightFeedback: MoonlightFeedbackRouter {
        routes.moonlightFeedback
    }

    var lidWatch: LidWatch {
        routes.lidWatch
    }

    var libraryMetadataStore: LibraryMetadataStore {
        routes.libraryMetadataStore
    }

    var machine: HostMachine {
        env.machine
    }

    var appVersion: String {
        env.appVersion
    }

    var loginItem: any LoginItemGateway {
        env.loginItem
    }

    var hardwareCaps: any HardwareCapabilitiesProviding {
        env.hardwareCaps
    }

    var audioOutputInfo: any AudioOutputInfoProviding {
        env.audioOutputInfo
    }

    var wakeSender: any WakePacketSending {
        env.wakeSender
    }

    var clock: any ClockPort {
        env.clock
    }

    var ticker: any MainActorTicker {
        env.ticker
    }
}

/// Immutable bundle of Layer-3 non-observable domain coordinators owned by `AppContainer`.
@MainActor
struct DomainCoordinators {
    let streamSettings: StreamSettingsCoordinator
    let binding: BindingCoordinator
    let slotComposition: SlotCompositionCoordinator
    let playInput: PlayInputCoordinator
    let playSession: PlaySessionCoordinator
    let discovery: DiscoveryAndPairingCoordinator
    let customConnection: CustomConnectionCoordinator
    let wakeOnLan: WakeOnLanCoordinator
    let library: GameLibraryCoordinator
    let setup: SetupWizardCoordinator
    let diagnostics: DiagnosticsCoordinator
    let lifecycle: AppLifecycleCoordinator
}
