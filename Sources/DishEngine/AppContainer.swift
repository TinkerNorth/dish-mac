// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Combine
import DishCore
import DishKernel
import Foundation
import GameController

/// Headless non-observable composition root owning the Layer-2 engine runtime,
/// Layer-3 domain coordinators, and the 6 thin UI stores (`ERR-R4-17`).
/// Never injected into SwiftUI `.environment(...)` (enforced by `ViewPurityTests` `V6`).
@MainActor
package final class AppContainer {

    package let playSession: PlaySessionStore
    package let connections: ConnectionsStore
    package let controllers: ControllersStore
    package let library: LibraryStore
    package let settings: SettingsStore
    package let diagnostics: DiagnosticsStore

    let runtime: EngineRuntime
    let coordinators: DomainCoordinators
    let observerBridge: AppContainerObserverBridge

    init(
        store: ConnectionStore,
        lifecycle: LifecycleSignals = .none,
        defaults: UserDefaults,
        hardware: HostHardware = .none,
        manifestGateway: ManifestGateway? = nil,
        appVersion: String = "0.0.0",
        crashLog: CrashLog = CrashLog(url: URL(fileURLWithPath: "/dev/null")),
        crashUploader: CrashUploader? = nil,
        moonlight: MoonlightConnectionManager? = nil,
        discovery: WifiConnectionManager.DiscoveryPaths = .none,
        approvalPolling: WifiConnectionManager.ApprovalPolling = .standard,
        controllerDbGateway: ControllerDbGateway? = nil,
        controllerDbCache: ControllerDbCache? = nil,
        machine: HostMachine = .current(),
        deviceConditions: DeviceConditionsReading = .none,
        loginItem: (any LoginItemGateway)? = nil,
        nowPlaying: (any ScreenNowPlayingGateway)? = nil,
        libraryMetadataStore: LibraryMetadataStore? = nil,
        wakeSender: any WakePacketSending = InertWakePacketSender(),
        clock: any ClockPort = SystemClock(),
        ticker: any MainActorTicker = TimerTicker()
    ) {
        var options = AppContainerOptions(store: store, defaults: defaults)
        options.hardware = hardware
        options.manifestGateway = manifestGateway
        options.appVersion = appVersion
        options.crashLog = crashLog
        options.crashUploader = crashUploader
        options.moonlight = moonlight
        options.discovery = discovery
        options.approvalPolling = approvalPolling
        options.controllerDbGateway = controllerDbGateway
        options.controllerDbCache = controllerDbCache
        options.machine = machine
        options.deviceConditions = deviceConditions
        options.loginItem = loginItem
        options.nowPlaying = nowPlaying
        options.libraryMetadataStore = libraryMetadataStore
        options.wakeSender = wakeSender
        options.clock = clock
        options.ticker = ticker
        let rt = AppContainerFactory.makeRuntime(options)
        let uiStores = DishStoreSet()
        playSession = uiStores.playSession
        connections = uiStores.connections
        controllers = uiStores.controllers
        library = uiStores.library
        settings = uiStores.settings
        diagnostics = uiStores.diagnostics
        runtime = rt
        coordinators = AppContainerFactory.makeCoordinators(runtime: rt, stores: uiStores)
        observerBridge = AppContainerObserverBridge()
        uiStores.attach(to: self)
        PerfSignposts.withInterval("Startup.WireObservers") {
            observerBridge.wireAll(container: self, lifecycle: lifecycle)
        }
    }

    package convenience init(
        lifecycle: LifecycleSignals,
        appVersion: String,
        crashLog: CrashLog,
        crashUploader: CrashUploader,
        loginItem: any LoginItemGateway,
        nowPlaying: any ScreenNowPlayingGateway
    ) {
        let defaults = UserDefaults.standard
        let keyStore = KeychainKeyStore(keychain: nil)
        let standing = InstallIdentity(
            defaults: defaults,
            mac: IOKitMac(),
            pairingKeyIds: keyStore.pairingKeyIds,
            removePairingKey: keyStore.removePairingKey,
            removeMoonlightIdentity: { MoonlightIdentityStore.removeStored(keychain: nil) }
        ).settle()
        let activeKeyStore = InstallIdentity.effectiveKeyStore(standing: standing, backing: keyStore)
        let store = ConnectionStore(defaults: defaults, keyStore: activeKeyStore)
        let gateway = MoonlightGateway(identity: nil, pins: store.pinVault)
        let hardware = HostHardware.live
        let moonlight = MoonlightConnectionManager(
            store: MoonlightHostStore(defaults: defaults),
            gateway: gateway,
            identity: nil,
            edges: LiveMoonlightSessionEdges(soundPlayer: hardware.soundPlayer),
            discoverOutcome: { await MoonlightDiscovery.discoverOutcome() },
            startContinuousBrowse: { MoonlightDiscovery.browseContinuously(onUpdate: $0) }
        )
        self.init(
            store: store,
            lifecycle: lifecycle,
            defaults: defaults,
            hardware: hardware,
            manifestGateway: AppContainerFactory.releaseManifestGateway(),
            appVersion: appVersion,
            crashLog: crashLog,
            crashUploader: crashUploader,
            moonlight: moonlight,
            discovery: .live,
            controllerDbGateway: AppContainerFactory.controllerDbClient(),
            controllerDbCache: .live(),
            deviceConditions: .live,
            loginItem: loginItem,
            nowPlaying: nowPlaying,
            libraryMetadataStore: .live(),
            wakeSender: SystemWakePacketSender()
        )
        if standing == .own {
            AppContainerFactory.mintMoonlightIdentity(into: moonlight, gateway: gateway)
        }
    }
}

private extension HostHardware {
    static var live: HostHardware {
        HostHardware(
            controllers: GCController.controllers(),
            controllerNews: .default,
            hidPads: DirectPadReaders([IOKitHidPadReader(), XusbPadReader(bus: IOUSBHostXusbBus())]),
            hidCapture: IOKitHidReportCapture(),
            hidCensus: IOKitHidCensus(),
            usbDescriptors: IOKitUsbDescriptorReader(),
            battery: liveHostBattery,
            wakeInhibitor: { IOKitWakeInhibitor() },
            clamshell: IOKitClamshellState(),
            padAudio: AudioDependencies(
                ports: CoreAudioPorts(),
                functions: PadAudioFunctionSource(asyncRead: CoreAudioDeviceCatalog.devices),
                permission: .system()
            ),
            decoders: SystemHardwareCapabilitiesProvider(),
            soundOutput: CoreAudioOutputInfoProvider(),
            soundPlayer: ScreenAudioPlayer.onThisMac
        )
    }
}

// MARK: - AppKit / Scene / Intent Integration Surface

package extension AppContainer {

    var background: BackgroundPreferenceStore {
        runtime.prefs.background
    }

    var updates: UpdateChecker {
        runtime.updates
    }

    var moonlight: MoonlightConnectionManager {
        runtime.moonlight
    }

    var failures: PassthroughSubject<ConnectionFailure, Never> {
        observerBridge.failures
    }

    var screenSoundEndedEvents: PassthroughSubject<SoundEndedMessage, Never> {
        observerBridge.screenSoundEndedEvents
    }

    var playAutoBoundEvents: PassthroughSubject<PlayAutoBindNotice, Never> {
        observerBridge.playAutoBoundEvents
    }

    var castTargetGoneEvents: PassthroughSubject<CastTargetGoneNotice, Never> {
        observerBridge.castTargetGoneEvents
    }

    var playOverlayToggleEvents: PassthroughSubject<Void, Never> {
        observerBridge.playOverlayToggleEvents
    }

    var playVirtualKeyboardToggleEvents: PassthroughSubject<Void, Never> {
        observerBridge.playVirtualKeyboardToggleEvents
    }

    var lidPausedStreaming: AnyPublisher<Void, Never> {
        runtime.lidWatch.lidPausedStreaming.eraseToAnyPublisher()
    }

    var slotsPublisher: AnyPublisher<[ControllerSlot], Never> {
        observerBridge.slotsSubject.eraseToAnyPublisher()
    }

    var liveHealthPublisher: AnyPublisher<LiveHealthSnapshot, Never> {
        observerBridge.liveHealthPublisher(runtime: runtime)
    }

    var padKeepsDisconnecting: AnyPublisher<String, Never> {
        runtime.input.paths.records.filter { $0.note == .keepsDisconnecting }.map(\.subject).eraseToAnyPublisher()
    }

    var onHostForgotten: ((String) -> Void)? {
        get { observerBridge.handlers.onHostForgotten }
        set { observerBridge.handlers.onHostForgotten = newValue }
    }

    /// The app's one main-actor ticker, for the banners and the Play window too.
    var ticker: any MainActorTicker {
        runtime.ticker
    }

    var hasLiveStream: Bool {
        controllers.slots.contains { slot in
            guard let id = slot.boundConnectionId, let conn = connections.connections.first(where: { $0.id == id }) else {
                return false
            }
            return conn.live == .connected || conn.live == .unstable
        }
    }

    var holdsActivePlayOrSound: Bool {
        runtime.screen.playWindow.isOpen || runtime.screen.menuBarSound.isHoldingSoundAlone
    }

    var hasActiveScreenToFlushOnQuit: Bool {
        runtime.screen.hasActiveScreenToFlushOnQuit
    }

    func flushScreenStopForQuit() async {
        await runtime.screen.flushStopForQuit()
    }

    /// Stops subsystem timers and reactive pipelines so the container graph can deallocate cleanly.
    func shutdown() {
        observerBridge.cancellables.removeAll()
        observerBridge.handlers = ObserverBridgeHandlers()
        coordinators.lifecycle.stop()
        coordinators.playInput.stop()
        coordinators.wakeOnLan.cancelAll()
        runtime.screen.stop()
        runtime.wakePipeline.stop()
        runtime.updates.stop()
        runtime.controllerDb.stop()
        runtime.audio.stop()
        runtime.diagnostics.stop()
        runtime.telemetry.stop()
        runtime.inspector.stop()
        runtime.bindingWatch.end()
    }

    func stopAllStreaming() {
        for conn in connections.connections where conn.live == .connected || conn.live == .unstable || conn.live == .connecting {
            coordinators.discovery.disconnect(conn.id)
        }
    }

    func quitMoonlightApp(_ hostId: String) {
        coordinators.discovery.quitMoonlightApp(hostId)
    }

    func undoAutoBind(slotIds: [String]) {
        coordinators.playSession.undoAutoBind(slotIds: slotIds)
    }

    func setPlayWindowCallbacks(open: @escaping () -> Void, close: @escaping () -> Void) {
        observerBridge.handlers.onPlayWindowOpen = open
        observerBridge.handlers.onPlayWindowClose = close
    }

    func setScreenNowPlayingTitle(_ titleProvider: @escaping () -> String) {
        runtime.screenBridge.nowPlayingTitleProvider = titleProvider
    }

    func setScreenDisplayMetricsProvider(_ provider: @escaping () -> ScreenDisplayMetrics) {
        runtime.screenBridge.displayMetricsProvider = provider
    }

    func setRemoteClipboardHandler(_ handler: @escaping (String, String) -> Void) {
        observerBridge.handlers.onRemoteClipboard = handler
    }

    func setPlayOverlayInteractionBlocked(_ blocked: Bool) {
        coordinators.playInput.setPlayOverlayInteractionBlocked(blocked)
    }

    func updateDisplayMetrics(_ metrics: ScreenDisplayMetrics) {
        coordinators.lifecycle.updateDisplayMetrics(metrics)
    }

    func fetchAppArt(
        connectionId: String,
        appId: String,
        variant: ScreenAppArtVariant = .cover,
        ifNoneMatch: String? = nil
    ) async -> AppArtFetchResult {
        await coordinators.library.fetchAppArt(
            connectionId: connectionId,
            appId: appId,
            variant: variant,
            ifNoneMatch: ifNoneMatch
        )
    }

    func performConnectionAction(_ action: ConnectionAction) {
        let disc = coordinators.discovery
        let wake = coordinators.wakeOnLan
        let stream = coordinators.streamSettings
        switch action {
        case let .reconnect(id): disc.reconnect(id)
        case let .disconnect(id): disc.disconnect(id)
        case let .pair(id): disc.pairConnection(id)
        case let .beginPairing(server): disc.beginPairing(server)
        case let .cancelPairing(id): disc.cancelPairing(id)
        case let .cancelConnectionPairing(id): disc.cancelConnectionPairing(id)
        case let .cancelMoonlightPairing(id): disc.cancelMoonlightPairing(id)
        case let .submitPin(serverId, pin): disc.submitPin(serverId, pin: pin)
        case let .newCode(id): disc.newCode(id)
        case let .newMoonlightCode(id): disc.newMoonlightCode(id)
        case .showPairingOverlay: disc.showPairingOverlay()
        case .minimizePairingOverlay: disc.minimizePairingOverlay()
        case .showMoonlightPinOverlay: disc.showMoonlightPinOverlay()
        case .minimizeMoonlightPinOverlay: disc.minimizeMoonlightPinOverlay()
        case let .forget(id): disc.forget(id)
        case let .requestForget(id): disc.requestForget(id)
        case .confirmForget: disc.confirmForget()
        case .cancelForget: disc.cancelForget()
        case let .wake(id): wake.wakePc(connectionId: id)
        case let .cancelWake(id): wake.cancelWake(connectionId: id)
        case let .cancelActive(id):
            if !wake.cancelWake(connectionId: id) {
                disc.cancelConnectionPairing(id)
                disc.disconnect(id)
            }
        case let .sleep(id): wake.sleepPc(connectionId: id)
        case let .pickMoonlightApp(hostId, appId): disc.pickMoonlightApp(hostId, appId: appId)
        case let .performSatellite(act, cid): disc.perform(act, on: cid)
        case let .performMoonlight(act, hostId): disc.perform(act, onHost: hostId)
        case let .setMacAddress(mac, cid): wake.setMacAddress(mac, for: cid)
        case let .setPreferredProtocol(proto, cid): wake.setPreferredProtocol(proto, for: cid)
        case let .setPcStreamOverride(override, cid): stream.setPcStreamOverride(override, for: cid)
        case let .resetPcStreamOverride(cid): stream.resetPcStreamOverride(for: cid)
        case let .setClipboardSync(on, cid): stream.setClipboardSyncEnabled(on, for: cid)
        case let .setSwapCommandControl(swap, cid): stream.setSwapCommandControl(swap, for: cid)
        }
    }
}
