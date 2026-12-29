// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishKernel
import Foundation

/// Production Wake-on-LAN UDP magic packet sender conforming to `WakePacketSending`.
struct SystemWakePacketSender: WakePacketSending, Sendable {
    @discardableResult
    func sendMagicPacket(macAddress: String, ipAddress: String) -> Bool {
        WakeOnLan.send(macAddress: macAddress, ipAddress: ipAddress)
    }
}

/// Consolidated construction options for `AppContainer` so runtime factories stay concise.
@MainActor
struct AppContainerOptions {
    var inhibitor: WakeInhibitor?
    var store = ConnectionStore()
    var defaults: UserDefaults = .standard
    var manifestGateway: ManifestGateway?
    var appVersion = "0.0.0"
    var crashLog = CrashLog(url: URL(fileURLWithPath: "/dev/null"))
    var audioDependencies: AudioDependencies?
    var crashUploader: CrashUploader?
    var moonlight: MoonlightConnectionManager?
    var clamshell: ClamshellStateReading?
    var hidCensus: HidCensusReading?
    var hidPads: HidPadReading?
    var hidCapture: HidReportCapturing?
    var discovery: WifiConnectionManager.DiscoveryPaths = .live
    var approvalPolling: WifiConnectionManager.ApprovalPolling = .standard
    var controllerDbGateway: ControllerDbGateway?
    var controllerDbCache: ControllerDbCache?
    var machine: HostMachine = .current()
    var deviceConditions: DeviceConditionsReading = .none
    var loginItem: (any LoginItemGateway)?
    var nowPlaying: (any ScreenNowPlayingGateway)?
    var libraryMetadataStore: LibraryMetadataStore?
    var hardwareCaps: any HardwareCapabilitiesProviding = SystemHardwareCapabilitiesProvider()
    var audioOutputInfo: any AudioOutputInfoProviding = CoreAudioOutputInfoProvider()
    var wakeSender: any WakePacketSending = SystemWakePacketSender()
    var clock: any ClockPort = SystemClock()
    var ticker: any MainActorTicker = TimerTicker()
}

@MainActor
private struct PrimaryCoordinators {
    let streamSettings: StreamSettingsCoordinator
    let binding: BindingCoordinator
    let slotComposition: SlotCompositionCoordinator
    let playInput: PlayInputCoordinator
    let playSession: PlaySessionCoordinator
    let discovery: DiscoveryAndPairingCoordinator
    let customConnection: CustomConnectionCoordinator
}

/// Composition-root factory helpers for `AppContainer`.
enum AppContainerFactory {

    @MainActor
    static func makeRuntime(_ opt: AppContainerOptions) -> EngineRuntime {
        let wifi = WifiConnectionManager(store: opt.store, approvalPolling: opt.approvalPolling, discovery: opt.discovery)
        let moon = opt.moonlight ?? defaultMoonlight(defaults: opt.defaults, store: opt.store)
        let hub = ConnectionHub(wifi: wifi, store: opt.store, moonlight: moon)
        let prefs = AppPreferenceStores(defaults: opt.defaults)
        let controllerDb = PerfSignposts.withInterval("Startup.ControllerDb") {
            controllerDbSource(prefs.controllerDb, gateway: opt.controllerDbGateway, cache: opt.controllerDbCache)
        }
        let paths = inputPaths(prefs, reader: opt.hidPads, capture: opt.hidCapture, index: controllerDb.index.state)
        let input = GameControllerInput(paths: paths)
        let pipeline = WakePipeline(
            hub: hub,
            processor: input.processor,
            keepAwake: prefs.keepAwake,
            inhibitor: opt.inhibitor ?? IOKitWakeInhibitor()
        )
        let screenBridge = ClosureScreenHostBridge()
        let screen = ScreenCoordinator(
            wifi: wifi,
            hostBridge: screenBridge,
            nowPlaying: opt.nowPlaying ?? NoopScreenNowPlayingGateway(),
            audioOutputInfo: opt.audioOutputInfo,
            clock: opt.clock,
            ticker: opt.ticker
        )
        let core = CoreSubsystems(
            store: opt.store,
            wifi: wifi,
            moonlight: moon,
            hub: hub,
            input: input,
            prefs: prefs,
            controllerDb: controllerDb,
            wakePipeline: pipeline,
            audio: audioPipeline(hub: hub, wifi: wifi, input: input, slots: prefs.slots, dependencies: opt.audioDependencies),
            screen: screen,
            screenBridge: screenBridge
        )
        return assembleRuntime(opt: opt, core: core)
    }

    @MainActor
    private static func assembleRuntime(opt: AppContainerOptions, core: CoreSubsystems) -> EngineRuntime {
        let diagLog = DiagnosticsLogStore()
        let gate = ForwardingGate()
        let routing = InputRouting()
        let (outcomes, bench, inspector) = inspectorTests(core.input)
        let diag = makeDiagnosticsSubsystems(opt: opt, core: core, diagLog: diagLog, inspectorSet: (outcomes, bench, inspector))
        let routes = RoutingSubsystems(
            telemetry: TelemetrySource(),
            bindingWatch: BindingApplyWatch(),
            gate: gate,
            routing: routing,
            returnPaths: ReturnPathRouter(feedback: core.input.feedback),
            moonlightFeedback: MoonlightFeedbackRouter(actuators: .live(core.input), gate: gate, table: routing.table),
            lidWatch: LidWatch(clamshell: opt.clamshell ?? IOKitClamshellState()),
            libraryMetadataStore: opt.libraryMetadataStore ?? LibraryMetadataStore()
        )
        let env = EnvironmentPorts(
            machine: opt.machine,
            appVersion: opt.appVersion,
            loginItem: opt.loginItem ?? NoopLoginItemGateway(),
            hardwareCaps: opt.hardwareCaps,
            audioOutputInfo: opt.audioOutputInfo,
            wakeSender: opt.wakeSender,
            clock: opt.clock,
            ticker: opt.ticker
        )
        return EngineRuntime(core: core, diag: diag, routes: routes, env: env)
    }

    @MainActor
    private static func makeDiagnosticsSubsystems(
        opt: AppContainerOptions,
        core: CoreSubsystems,
        diagLog: DiagnosticsLogStore,
        inspectorSet: (PadOutcomesStore, FeedbackBenchRunner, InputInspector)
    ) -> DiagnosticsSubsystems {
        DiagnosticsSubsystems(
            updates: updateChecker(preferences: core.prefs.updates, manifestGateway: opt.manifestGateway, appVersion: opt.appVersion),
            diagnostics: diagnosticsSource(
                wifi: core.wifi,
                hub: core.hub,
                moonlight: core.moonlight,
                census: opt.hidCensus,
                machine: opt.machine
            ),
            diagnosticsLog: diagLog,
            recorder: DiagnosticsRecorder(store: diagLog),
            crashLog: opt.crashLog,
            crashReporting: CrashReportingController(defaults: opt.defaults, uploader: opt.crashUploader),
            inspector: inspectorSet.2,
            outcomes: inspectorSet.0,
            bench: inspectorSet.1,
            reportPreparation: ReportPreparationSource(
                snapshots: { [weak wifi = core.wifi] in await wifi?.connectionSnapshots() ?? [:] },
                conditions: opt.deviceConditions
            )
        )
    }
}

extension AppContainerFactory {

    @MainActor
    static func makeCoordinators(runtime rt: EngineRuntime, stores: DishStoreSet) -> DomainCoordinators {
        weak var playInputRef: PlayInputCoordinator?
        let streamSettings = makeStreamSettings(runtime: rt, stores: stores) { _, swap in
            playInputRef?.playInputRouter.setSwapCommandControl(swap)
        }
        let playInput = PlayInputCoordinator(
            runtime: rt,
            playSessionStore: stores.playSession,
            controllersStore: stores.controllers,
            streamSettings: streamSettings
        )
        playInputRef = playInput
        let playCoord = PlaySessionCoordinator(
            runtime: rt,
            playSessionStore: stores.playSession,
            connectionsStore: stores.connections,
            controllersStore: stores.controllers,
            streamSettings: streamSettings,
            playInput: playInput
        )
        let discovery = DiscoveryAndPairingCoordinator(runtime: rt, connectionsStore: stores.connections)
        let custom = CustomConnectionCoordinator(runtime: rt, connectionsStore: stores.connections, discovery: discovery)
        let binding = BindingCoordinator(runtime: rt, controllersStore: stores.controllers, connectionsStore: stores.connections)
        let slotComp = SlotCompositionCoordinator(
            runtime: rt,
            controllersStore: stores.controllers,
            connectionsStore: stores.connections,
            binding: binding
        )
        let primary = PrimaryCoordinators(
            streamSettings: streamSettings,
            binding: binding,
            slotComposition: slotComp,
            playInput: playInput,
            playSession: playCoord,
            discovery: discovery,
            customConnection: custom
        )
        return finishCoordinators(runtime: rt, stores: stores, primary: primary)
    }

    @MainActor
    private static func makeStreamSettings(
        runtime rt: EngineRuntime,
        stores: DishStoreSet,
        onSwapChanged: @escaping (String, Bool) -> Void
    ) -> StreamSettingsCoordinator {
        StreamSettingsCoordinator(
            store: rt.store,
            screen: rt.screen,
            moonlight: rt.moonlight,
            globalPreferences: rt.prefs.globalStream,
            hardwareCaps: rt.hardwareCaps,
            audioOutputInfo: rt.audioOutputInfo,
            connectionsStore: stores.connections,
            libraryStore: stores.library,
            onSwapCommandControlChanged: onSwapChanged
        )
    }

    @MainActor
    private static func finishCoordinators(
        runtime rt: EngineRuntime,
        stores: DishStoreSet,
        primary: PrimaryCoordinators
    ) -> DomainCoordinators {
        let wakeOnLan = WakeOnLanCoordinator(
            store: rt.store,
            hub: rt.hub,
            wifi: rt.wifi,
            moonlight: rt.moonlight,
            screen: rt.screen,
            connectionsStore: stores.connections,
            wakeSender: rt.wakeSender,
            clock: rt.clock,
            ticker: rt.ticker
        )
        let libraryCoord = GameLibraryCoordinator(
            screen: rt.screen,
            moonlight: rt.moonlight,
            metadataStore: rt.libraryMetadataStore,
            libraryStore: stores.library
        )
        let setup = SetupWizardCoordinator(input: rt.input, hub: rt.hub, connectionsStore: stores.connections)
        let diagCoord = DiagnosticsCoordinator(runtime: rt, diagnosticsStore: stores.diagnostics, settingsStore: stores.settings)
        let lifecycle = AppLifecycleCoordinator(
            runtime: rt,
            settingsStore: stores.settings,
            discovery: primary.discovery,
            customConnection: primary.customConnection,
            binding: primary.binding,
            setup: setup,
            diagnostics: diagCoord,
            playInput: primary.playInput
        )
        return DomainCoordinators(
            streamSettings: primary.streamSettings,
            binding: primary.binding,
            slotComposition: primary.slotComposition,
            playInput: primary.playInput,
            playSession: primary.playSession,
            discovery: primary.discovery,
            customConnection: primary.customConnection,
            wakeOnLan: wakeOnLan,
            library: libraryCoord,
            setup: setup,
            diagnostics: diagCoord,
            lifecycle: lifecycle
        )
    }

    @MainActor
    static func mintMoonlightIdentity(into manager: MoonlightConnectionManager, gateway: MoonlightGateway) {
        Task.detached(priority: .utility) {
            guard let identity = MoonlightIdentityStore.loadOrCreate() else { return }
            await MainActor.run {
                gateway.adoptIdentity(identity)
                manager.adoptIdentity(identity)
            }
        }
    }

    @MainActor
    static func defaultMoonlight(defaults: UserDefaults, store: ConnectionStore) -> MoonlightConnectionManager {
        MoonlightConnectionManager(
            store: MoonlightHostStore(defaults: defaults),
            gateway: MoonlightGateway(identity: nil, pins: store.pinVault),
            identity: nil
        )
    }

    @MainActor
    static func updateChecker(
        preferences: UpdatePreferenceStore,
        manifestGateway: ManifestGateway?,
        appVersion: String
    ) -> UpdateChecker {
        UpdateChecker(preferences: preferences, gateway: manifestGateway ?? releaseManifestGateway(), currentVersion: appVersion)
    }

    @MainActor
    static func diagnosticsSource(
        wifi: WifiConnectionManager,
        hub: ConnectionHub,
        moonlight: MoonlightConnectionManager,
        census: HidCensusReading?,
        machine: HostMachine
    ) -> DiagnosticsSource {
        DiagnosticsSource(
            wifi: wifi,
            hub: hub,
            moonlight: moonlight,
            census: census ?? IOKitHidCensus(),
            issueHost: IssueHost(model: machine.model, osMajor: machine.osMajor)
        )
    }

    @MainActor
    static func inspectorTests(_ input: GameControllerInput) -> (PadOutcomesStore, FeedbackBenchRunner, InputInspector) {
        let outcomes = PadOutcomesStore()
        let bench = FeedbackBenchRunner(feedback: input.feedback, outcomes: outcomes)
        return (outcomes, bench, InputInspector(processor: input.processor, outcomes: outcomes))
    }

    @MainActor
    static func audioPipeline(
        hub: ConnectionHub,
        wifi: WifiConnectionManager,
        input: GameControllerInput,
        slots: SlotPreferenceStore,
        dependencies: AudioDependencies?
    ) -> AudioPipeline {
        AudioPipeline(hub: hub, wifi: wifi, input: input, slotPreferences: slots, dependencies: dependencies ?? .live())
    }

    @MainActor
    static func inputPaths(
        _ prefs: AppPreferenceStores,
        reader: HidPadReading?,
        capture: HidReportCapturing?,
        index: ControllerIndex
    ) -> InputPaths {
        InputPaths(
            choices: prefs.usbPaths,
            remaps: prefs.remaps,
            reader: reader ?? InertHidPadReader(),
            capture: capture ?? InertHidReportCapture(),
            controllerIndex: index
        )
    }

    @MainActor
    static func controllerDbSource(
        _ preferences: ControllerDbPreferenceStore,
        gateway: ControllerDbGateway?,
        cache: ControllerDbCache?
    ) -> ControllerDbSource {
        ControllerDbSource(
            bundledBundle: CoreResourceBundle.core,
            cache: cache ?? ControllerDbCache(directory: scratchCacheDirectory()),
            gateway: gateway ?? OfflineControllerDbGateway(),
            preferences: preferences
        )
    }

    static func controllerDbClient() -> ControllerDbGateway {
        guard let base = URL(string: ControllerDbSchedule.baseURLString) else { return OfflineControllerDbGateway() }
        return ControllerDbHTTPClient(base: base)
    }

    static func releaseManifestGateway() -> ManifestGateway {
        guard let url = URL(string: UpdateManifest.latestManifestURLString) else {
            return URLSessionManifestGateway(url: URL(fileURLWithPath: "/dev/null"))
        }
        return URLSessionManifestGateway(url: url)
    }

    private static func scratchCacheDirectory() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("dish-controller-db-\(UUID().uuidString)")
    }
}
