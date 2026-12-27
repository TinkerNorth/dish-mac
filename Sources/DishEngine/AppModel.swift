// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Combine
import DishCore
import DishKernel
import Foundation
import Observation

/// The composition root: owns the network and input layers, derives the slot
/// list the UI binds, routes the hot path, and relays the manager's failures
/// as data for the app to word.
@MainActor
@Observable
package final class AppModel {

    let store: ConnectionStore
    package let wifi: WifiConnectionManager
    let hub: ConnectionHub
    let input: GameControllerInput
    let wake: WakeStateController
    package let device: DevicePreferenceStore
    package let textSize: TextSizePreferenceStore
    package let settings: FeatureSettings
    package let theme: ThemePreferenceStore
    package let background: BackgroundPreferenceStore
    package let menuBar: MenuBarPreferenceStore
    package let keepAwake: KeepAwakePreferenceStore
    package let updatePreferences: UpdatePreferenceStore
    package let updates: UpdateChecker
    /// The per-controller switches beneath the global ones.
    package let slotPreferences: SlotPreferenceStore
    /// Each pad's dead zones, handed to the processor as the pad attaches.
    package let deadzonePreferences: DeadzonePreferenceStore
    /// Events, sends and each pad's rates, ticking while Home or Controllers shows.
    package let telemetry = TelemetrySource()
    /// The one binding apply's ears and clock.
    let bindingWatch = BindingApplyWatch()
    /// What the Diagnostics page reads, ticking while it shows.
    package let diagnostics: DiagnosticsSource
    /// The flight recorder's lines.
    package let diagnosticsLog = DiagnosticsLogStore()
    /// The crash log an earlier run may have left.
    package let crashLog: CrashLog
    /// Controller audio: the routes, the mutes, the permission, the engine.
    let audio: AudioPipeline
    /// Protocol-6 screen, sound & apps control plane + media lane coordinator.
    let screen: ScreenCoordinator
    /// The input inspector, armed on one controller while its page shows.
    package let inspector: InputInspector
    /// The Share crash reports switch; the uploader behind it is the app's.
    package let crashReporting: CrashReportingController
    /// The Moonlight hosts: discovery, pairing, and the sessions the bindings ask for.
    package let moonlight: MoonlightConnectionManager
    /// The controller data in force and its check against the website.
    package let controllerDb: ControllerDbSource
    package let controllerDbPreferences: ControllerDbPreferenceStore
    package let playTelemetryPreferences: PlayTelemetryPreferenceStore
    package let globalStreamPreferences: GlobalStreamSettingsStore
    /// "Did it work?" after each inspector test.
    package let outcomes: PadOutcomesStore
    /// The inspector's feedback tests, run from this Mac alone.
    let bench: FeedbackBenchRunner
    /// A support report's preparation: each live host asked, the Mac read.
    let reportPreparation: ReportPreparationSource
    /// The Mac's model and macOS, for the issue match and the bundle.
    let machine: HostMachine
    let appVersion: String
    let loginItem: any LoginItemGateway

    package internal(set) var slots: [ControllerSlot] = [] {
        didSet { slotsSubject.send(slots) }
    }

    /// Remembered controllers that are not currently attached (for C15 / B12 cards).
    package internal(set) var offlineSlots: [ControllerSlot] = []

    package internal(set) var connections: [ConnectionSummary] = []
    package internal(set) var discoveredConnections: [ConnectionSummary] = []
    /// Each bound slot's switches in force: the store's, with a Steam
    /// Controller's trackpad pick resolved against its model and its binding
    /// as the slot list was last rebuilt. The routing table reads these, so
    /// the wire sees the resolution the slot list and the lanes see; an
    /// unbound slot has no route for them to reach.
    var boundPreferences: [String: SlotPreferences] = [:] {
        didSet { boundPreferencesSubject.send(boundPreferences) }
    }

    /// The satellite whose pairing attempt is active.
    package internal(set) var pairingTarget: DiscoveredServer?
    /// Whether the shell-owned pairing overlay is shown (can be minimized without cancelling pairing).
    package internal(set) var pairingOverlayVisible = true
    /// The Moonlight host that minted a PIN for the user to type into it.
    package internal(set) var moonlightPin: MoonlightPinPrompt?
    /// Modal-free unified Custom connection overlay presentation (D-83).
    package internal(set) var customConnectionSheet = CustomConnectionSheetState()
    /// The most recent failure, until the app clears it.
    package internal(set) var lastFailure: ConnectionFailure?
    /// Every failure as it happens, for a banner.
    @ObservationIgnored package let failures = PassthroughSubject<ConnectionFailure, Never>()
    /// Background sound-ended toast events surfaced when Dish is active.
    @ObservationIgnored package let screenSoundEndedEvents = PassthroughSubject<SoundEndedMessage, Never>()
    /// Auto-bind notices when playing an app on another screen binds connected unbound pads (D-91).
    @ObservationIgnored package let playAutoBoundEvents = PassthroughSubject<PlayAutoBindNotice, Never>()
    /// The app-wide microphone word the header's chip shows.
    package private(set) var micIndicator = MicIndicatorState.hidden
    /// Whether the system lets Dish capture a microphone.
    package private(set) var micPermitted = true

    // Per-slice stored facts backing `shellFacts` and narrow page slices so
    // SwiftUI `@Observable` tracks only the slice each view actually reads.
    package internal(set) var wakeFacts = WakeState()
    package internal(set) var updateFacts = UpdateStatus()
    package internal(set) var updateClockFacts = UpdateCheckTime()
    package internal(set) var preferenceFacts = PreferenceFacts()
    /// D-96 / D-101 opt-in live telemetry HUD toggle & mode (`Off | Compact | Full`).
    package internal(set) var playTelemetryHudEnabled = false
    package internal(set) var playTelemetryHudMode: PlayTelemetryHudMode = .off
    /// D-101 Wake-on-LAN active & failed state per PC.
    package internal(set) var wakingConnectionIds: Set<String> = []
    package internal(set) var wakeFailedConnectionIds: Set<String> = []
    /// D-99 Game Mode FPS pointer-lock state & mode-switch toast message.
    package internal(set) var playPointerLocked = false
    /// D-99 / D-104 full app library catalog and scanning state per PC.
    package internal(set) var playLibraryApps: [String: [ScreenApp]] = [:]
    package internal(set) var libraryScanningConnectionIds: Set<String> = []
    /// D-103 active display metrics (live reactive for `Auto (...)` summary) and override revision.
    package internal(set) var displayMetrics = ScreenDisplayMetrics()
    package internal(set) var streamOverridesRevision = 0
    package internal(set) var crashLogPresent = false
    package internal(set) var crashLogText = ""
    package internal(set) var diagnosticsSnapshot = DiagnosticsSnapshot()
    package internal(set) var diagnosticsEvents: [DiagnosticsEvent] = []
    package internal(set) var inspectionFacts = InputInspection.disarmed
    package internal(set) var connectionsFacts = ConnectionsFacts()
    package internal(set) var forwardingFacts = ForwardingFlags()
    package internal(set) var deadzoneFacts: [String: DeadzoneSetting] = [:]
    package internal(set) var telemetryFacts = InputTelemetry()
    /// Per-host 1 Hz RTT & retry telemetry observed exclusively by tiny UI leaf views.
    package internal(set) var hostTelemetry: [String: HostLiveTelemetry] = [:]
    package internal(set) var bindingFacts = BindingFacts()
    package internal(set) var setupFacts: SetupWizardState?
    package internal(set) var controllerRegistering = false
    package internal(set) var inputPathFacts: [String: SlotInputPath] = [:]
    /// Scroll-grid-safe input-path facts (1 Hz raw rate / write jitter stripped).
    package internal(set) var inputPathGridFacts: [String: SlotInputPath] = [:]
    /// Resolved twin-slot alias chain (`oldSlotId -> latestSlotId`) across Standard <-> Direct swaps.
    package internal(set) var slotAliases: [String: String] = [:]
    /// Hardware-stable identity per visible slot ID.
    package internal(set) var slotIdentities: [String: LogicalPadIdentity] = [:]
    /// Remembered per-PC emulated controller type for D-005 `"Last used on <PC>"` recall.
    package internal(set) var lastUsedEmulateTypes: [SlotKey: Int] = [:]
    /// Reference depth for active unified Controller/Binding views across twin slot swaps.
    var bindingDraftAppearDepth = 0
    package internal(set) var directOfferFacts: [DirectOffer] = []
    package internal(set) var buttonCheckFacts: ButtonCheckFacts?
    package internal(set) var supportCaptureFacts: SupportCaptureFacts?
    package internal(set) var controllerDbFacts = ControllerDbStatus()
    package internal(set) var outcomeFacts = PadOutcomes()
    package internal(set) var benchRunFacts: [String: FeedbackTest] = [:]
    package internal(set) var reportPreparationFacts = ReportPreparationState.idle
    /// Narrow latency-stripped health state for `MenuBarIconLabel` (D-82).
    package internal(set) var liveHealth = LiveHealthSnapshot()
    /// True while the window is minimized, hidden, closed, or asleep: pauses
    /// `TimelineView` animations (`DishBar`, `DishDots`, `DishCrawl`, `DishSpinner`).
    package internal(set) var uiAnimationsPaused = false

    @ObservationIgnored let slotsSubject = CurrentValueSubject<[ControllerSlot], Never>([])
    @ObservationIgnored let windowVisibleSubject = CurrentValueSubject<Bool, Never>(false)
    @ObservationIgnored private let boundPreferencesSubject = CurrentValueSubject<[String: SlotPreferences], Never>([:])

    /// Thread-safe mirror of `settings` for the callback threads.
    let gate = ForwardingGate()
    let routing = InputRouting()
    private let returnPaths: ReturnPathRouter
    /// A host's rumble and lamp onto the pad bound to the number it names.
    let moonlightFeedback: MoonlightFeedbackRouter
    /// What the bindings last asked of the hosts, so an unchanged desire converges nothing.
    @ObservationIgnored var lastDesired: [String: [MoonlightPadRequest]] = [:]
    /// Bound slots whose connection streams.
    let streamingCount: Composer<Int>
    /// Whether a pad was used inside the keep-awake window.
    let activity: ControllerActivitySource
    /// How far the machine is held awake, from the count, the activity and
    /// the preferences; the wake controller follows it.
    let wakeState: Composer<WakeState>
    private let wakePipeline: WakePipeline
    private let recorder: DiagnosticsRecorder
    /// Whether the lid closed on a stream, across one sleep.
    let lidWatch: LidWatch
    @ObservationIgnored var foregroundWindowVisible = false
    @ObservationIgnored var hasWindowAppearanceEvent = false
    @ObservationIgnored var windowMiniaturized = false
    @ObservationIgnored let playInputRouter = PlayInputRouter()
    @ObservationIgnored var cachedPlaySinkConnectionId: String?
    @ObservationIgnored var cachedPlaySinkTargetId: ObjectIdentifier?
    @ObservationIgnored var cachedPlaySink: (any PlayInputSink)?
    @ObservationIgnored var cachedSwapCommandControlByPc: [String: Bool] = [:]
    @ObservationIgnored var libraryEtags: [String: String] = [:]
    @ObservationIgnored var playGamepadChordTask: Task<Void, Never>?
    @ObservationIgnored var wakeTasks: [String: Task<Void, Never>] = [:]
    @ObservationIgnored var systemAsleep = false
    @ObservationIgnored var appHidden = false
    @ObservationIgnored var appIsActive = true
    @ObservationIgnored var activeDiscoverySurfaces: Set<DiscoverySurface> = []
    @ObservationIgnored var localNetworkRecheckTask: Task<Void, Never>?
    @ObservationIgnored var customConnectionTask: Task<CustomConnectionOutcome, Never>?
    @ObservationIgnored var editAddressTask: Task<EditAddressResult, Never>?
    @ObservationIgnored var customConnectionAttemptId: UUID?
    @ObservationIgnored var applyResendTask: Task<Void, Never>?
    @ObservationIgnored var cancellables = Set<AnyCancellable>()

    /// The app's entry point: production stores, the host's lifecycle
    /// signals, the running build's version for the update check, the crash
    /// uploader behind the Share crash reports switch.
    package convenience init(
        lifecycle: LifecycleSignals,
        appVersion: String,
        crashLog: CrashLog,
        crashUploader: CrashUploader,
        loginItem: (any LoginItemGateway)? = nil,
        nowPlaying: (any ScreenNowPlayingGateway)? = nil
    ) {
        let store = ConnectionStore()
        let gateway = MoonlightGateway(identity: nil, pins: store.pinVault)
        let moonlight = MoonlightConnectionManager(
            store: MoonlightHostStore(),
            gateway: gateway,
            identity: nil,
            startContinuousBrowse: { MoonlightDiscovery.browseContinuously(onUpdate: $0) }
        )
        self.init(
            store: store,
            lifecycle: lifecycle,
            appVersion: appVersion,
            crashLog: crashLog,
            crashUploader: crashUploader,
            moonlight: moonlight,
            hidPads: DirectPadReaders([IOKitHidPadReader(), XusbPadReader(bus: IOUSBHostXusbBus())]),
            hidCapture: IOKitHidReportCapture(),
            controllerDbGateway: Self.controllerDbClient(),
            controllerDbCache: .live(),
            deviceConditions: .live,
            loginItem: loginItem,
            nowPlaying: nowPlaying
        )
        Self.mintMoonlightIdentity(into: moonlight, gateway: gateway)
    }

    init(
        inhibitor: WakeInhibitor? = nil,
        store: ConnectionStore = ConnectionStore(),
        lifecycle: LifecycleSignals = .none,
        defaults: UserDefaults = .standard,
        manifestGateway: ManifestGateway? = nil,
        appVersion: String = "0.0.0",
        crashLog: CrashLog = CrashLog(url: URL(fileURLWithPath: "/dev/null")),
        audioDependencies: AudioDependencies? = nil,
        crashUploader: CrashUploader? = nil,
        moonlight: MoonlightConnectionManager? = nil,
        clamshell: ClamshellStateReading? = nil,
        hidCensus: HidCensusReading? = nil,
        hidPads: HidPadReading? = nil,
        hidCapture: HidReportCapturing? = nil,
        discovery: WifiConnectionManager.DiscoveryPaths = .live,
        approvalPolling: WifiConnectionManager.ApprovalPolling = .standard,
        controllerDbGateway: ControllerDbGateway? = nil,
        controllerDbCache: ControllerDbCache? = nil,
        machine: HostMachine = .current(),
        deviceConditions: DeviceConditionsReading = .none,
        loginItem: (any LoginItemGateway)? = nil,
        nowPlaying: (any ScreenNowPlayingGateway)? = nil
    ) {
        let wifi = WifiConnectionManager(store: store, approvalPolling: approvalPolling, discovery: discovery)
        let moonlight = moonlight ?? Self.defaultMoonlight(defaults: defaults, store: store)
        let hub = ConnectionHub(wifi: wifi, store: store, moonlight: moonlight)
        let prefs = AppPreferenceStores(defaults: defaults)
        let controllerDb = PerfSignposts.withInterval("Startup.ControllerDb") {
            Self.controllerDbSource(prefs.controllerDb, gateway: controllerDbGateway, cache: controllerDbCache)
        }
        let paths = Self.inputPaths(prefs, reader: hidPads, capture: hidCapture, index: controllerDb.index.state)
        let input = GameControllerInput(paths: paths)
        let pipeline = WakePipeline(
            hub: hub,
            processor: input.processor,
            keepAwake: prefs.keepAwake,
            inhibitor: inhibitor ?? IOKitWakeInhibitor()
        )
        (self.store, self.wifi, self.moonlight, self.hub, self.input) = (store, wifi, moonlight, hub, input)
        (self.controllerDb, controllerDbPreferences, self.machine, self.appVersion, self.crashLog) = (
            controllerDb, prefs.controllerDb, machine, appVersion, crashLog
        )
        playTelemetryPreferences = prefs.playTelemetry
        playTelemetryHudEnabled = prefs.playTelemetry.state
        globalStreamPreferences = prefs.globalStream
        (device, textSize, settings, theme, background, menuBar) = (
            prefs.device, prefs.textSize, prefs.settings, prefs.theme, prefs.background, prefs.menuBar
        )
        self.loginItem = loginItem ?? NoopLoginItemGateway()
        (keepAwake, updatePreferences, slotPreferences, deadzonePreferences) = (
            prefs.keepAwake, prefs.updates, prefs.slots, prefs.deadzones
        )
        (streamingCount, activity, wakeState, wake) = (pipeline.streamingCount, pipeline.activity, pipeline.wakeState, pipeline.wake)
        wakePipeline = pipeline
        reportPreparation = ReportPreparationSource(snapshots: { await wifi.connectionSnapshots() }, conditions: deviceConditions)
        updates = Self.updateChecker(preferences: prefs.updates, manifestGateway: manifestGateway, appVersion: appVersion)
        diagnostics = Self.diagnosticsSource(wifi: wifi, hub: hub, moonlight: moonlight, census: hidCensus, machine: machine)
        recorder = DiagnosticsRecorder(store: diagnosticsLog)
        returnPaths = ReturnPathRouter(feedback: input.feedback)
        moonlightFeedback = MoonlightFeedbackRouter(actuators: .live(input), gate: gate, table: routing.table)
        audio = Self.audioPipeline(hub: hub, wifi: wifi, input: input, slots: prefs.slots, dependencies: audioDependencies)
        screen = ScreenCoordinator(wifi: wifi, nowPlaying: nowPlaying ?? NoopScreenNowPlayingGateway())
        (outcomes, bench, inspector) = Self.inspectorTests(input)
        crashReporting = CrashReportingController(defaults: defaults, uploader: crashUploader)
        lidWatch = LidWatch(clamshell: clamshell ?? IOKitClamshellState())
        PerfSignposts.withInterval("Startup.WireObservers") {
            wireObservers(pipeline: pipeline, lifecycle: lifecycle)
        }
    }

    /// The gate and the routing table installed first, then the observers
    /// in their order: the slot list and the routing table, the pipelines
    /// started, the return paths, the settings, the events and the host's
    /// lifecycle, and the remembered satellites last.
    private func wireObservers(pipeline: WakePipeline, lifecycle: LifecycleSignals) {
        wifi.deviceName = device.state
        gate.update(settings.flags)
        observeSlots()
        observeDeadzones()
        observeRoutingTable()
        observeMoonlight()
        observeDiagnostics()
        pipeline.start()
        updates.start()
        controllerDb.start()
        audio.start()
        startScreenCoordinator()
        observeMicIndicator()
        observeReturnPathWiring()
        observeSettings()
        observeEvents()
        observePairing()
        observeShellFacts()
        observeLiveHealth()
        refreshLoginItemStatus()
        observeDiscoveryLifecycle()
        installLifecycleHandling(lifecycle)
        if store.onboarding.localNetworkPrimed {
            wifi.autoReconnectAll()
        }
    }
}

extension AppModel {

    // MARK: - Wiring

    private func observeSlots() {
        let picks = Publishers.CombineLatest3(
            wifi.typeOverrides.statePublisher,
            wifi.motionStatus.statePublisher,
            slotPreferences.statePublisher
        )
        let sound = Publishers.CombineLatest3(audio.routes.statePublisher, audio.engine.statePublisher, audio.mutes.statePublisher)
        Publishers.CombineLatest4(
            input.slotsPublisher,
            hub.connectionsPublisher,
            hub.bindingsPublisher,
            Publishers.CombineLatest(picks, sound)
        )
        .sink { [weak self] gcSlots, connections, bindings, facts in
            let (overrides, motion, preferences) = facts.0
            let (routes, audio, mutes) = facts.1
            let snapshot = SlotFactsSnapshot(
                overrides: overrides,
                motion: motion,
                preferences: preferences,
                routes: routes,
                audio: audio,
                mutes: mutes
            )
            self?.rebuildSlots(gcSlots: gcSlots, connections: connections, bindings: bindings, facts: snapshot)
        }
        .store(in: &cancellables)
    }

    private func observeMicIndicator() {
        audio.indicator.statePublisher
            .sink { [weak self] state in self?.micIndicator = state }
            .store(in: &cancellables)
        audio.permission.statePublisher
            .sink { [weak self] permitted in self?.micPermitted = permitted }
            .store(in: &cancellables)
    }

    /// The flight recorder reads what the UI renders; the window's source
    /// reads the slot list the same way.
    private func observeDiagnostics() {
        diagnostics.useSlots { [weak self] in self?.slots ?? [] }
        diagnostics.useAudio { [weak self] slotId in self?.audio.padDiagnostics(slotId) }
        diagnostics.useBackgroundInput { [weak self] in self?.input.monitorsBackgroundEvents ?? false }
        hub.connectionsPublisher
            .sink { [weak self] rows in self?.recorder.observeLinks(rows) }
            .store(in: &cancellables)
        slotsSubject
            .sink { [weak self] slots in self?.recorder.observeSlots(slots) }
            .store(in: &cancellables)
    }

    /// The table and every connection's switches follow the bindings, the
    /// two pools, the global switches and the per-controller ones.
    private func observeRoutingTable() {
        let globalSwitches = settings.changes.prepend(())
        let switches = Publishers.CombineLatest(globalSwitches, boundPreferencesSubject.removeDuplicates())
        Publishers.CombineLatest4(hub.bindingsPublisher, wifi.connectionsPublisher, moonlight.connectionsPublisher, switches)
            .sink { [weak self] bindings, pool, hosts, switches in
                self?.refreshRouting(bindings: bindings, pool: pool, hosts: hosts, preferences: switches.1)
            }
            .store(in: &cancellables)
    }

    /// One fold feeds both the hot path's table and the descriptors: a
    /// changed claim re-sends a live slot's descriptor whole.
    private func refreshRouting(
        bindings: [String: String],
        pool: [String: WifiConnection],
        hosts: [String: MoonlightConnection],
        preferences: [String: SlotPreferences]
    ) {
        let global = settings.flags
        let flags = slotFlags(bindings: bindings, global: global, preferences: preferences)
        let snapshot = routeSnapshot(bindings: bindings, pool: pool, flags: flags, global: global, moonlight: hosts)
        routing.publish(snapshot, to: input.processor)
        returnPaths.route(snapshot, global: global)
        for conn in pool.values {
            conn.setForwardingFlags(global)
            conn.setSlotFlags(flags)
        }
    }

    private func observeReturnPathWiring() {
        wifi.connectionsPublisher
            .sink { [weak self] pool in
                self?.returnPaths.wire(pool)
                self?.followClients(pool)
            }
            .store(in: &cancellables)
    }

    /// A feed's route holds its connection's live client, so a connect or a
    /// teardown hands every pad its route again.
    private func followClients(_ pool: [String: WifiConnection]) {
        for conn in pool.values {
            conn.onClientChanged = { [weak self] in
                guard let self else { return }
                routing.republish(to: input.processor)
            }
        }
    }

    private func observeEvents() {
        wifi.events
            .sink { [weak self] event in self?.handle(event) }
            .store(in: &cancellables)
    }

    private func handle(_ event: ConnectionEvent) {
        switch event {
        case let .pairingRequired(server): beginPairing(server)
        case let .failure(failure): report(failure)
        case let .pairingFailed(serverId, failure): reportPairingFailure(serverId: serverId, failure)
        }
    }

    func report(_ failure: ConnectionFailure) {
        lastFailure = failure
        failures.send(failure)
    }
}
