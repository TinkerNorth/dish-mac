// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishKernel
import DishKernelProbes
import Foundation
import XCTest
@testable import DishCore
@testable import DishEngine

/// Direct `< 2 ms` unit tests for Wave-3 Layer-3 non-`@Observable` coordinators
/// using injected `ClockPort`, `MainActorTicker`, `HardwareCapabilitiesProviding`,
/// `AudioOutputInfoProviding`, `WakePacketSending`, and `FakeScreenRestGateway`.
@MainActor
final class Wave3CoordinatorsUnitTests: XCTestCase {

    private var suite: String!
    private var defaults: UserDefaults!

    private static let inertDiscovery = WifiConnectionManager.DiscoveryPaths(
        scan: { WifiConnectionManager.ScanResult(broadcast: [], mdns: []) }
    )

    override func setUp() async throws {
        try await super.setUp()
        suite = "dish.test.wave3.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suite)
    }

    override func tearDown() async throws {
        defaults.removePersistentDomain(forName: suite)
        try await super.tearDown()
    }

    // MARK: - StreamSettingsCoordinator (3-tier cascade + injected hardware probes)

    func testStreamSettingsCascadeAndHardwarePorts() {
        let store = ConnectionStore(defaults: defaults, keyStore: InMemoryKeyStore())
        let wifi = WifiConnectionManager(store: store, discovery: Self.inertDiscovery)
        let screen = ScreenCoordinator(wifi: wifi, restGateway: FakeScreenRestGateway(), ticker: ManualTicker())
        let moonlight = MoonlightConnectionManager(
            store: MoonlightHostStore(defaults: defaults),
            gateway: MoonlightGateway(identity: nil, pins: store.pinVault),
            identity: nil,
            discover: { [] }
        )
        let globalPrefs = GlobalStreamSettingsStore(defaults: defaults)
        let connectionsStore = ConnectionsStore()
        let libraryStore = LibraryStore()
        var swapEvents: [(String, Bool)] = []
        let coordinator = StreamSettingsCoordinator(
            store: store,
            screen: screen,
            moonlight: moonlight,
            globalPreferences: globalPrefs,
            hardwareCaps: StubHardwareCaps(av1: false),
            audioOutputInfo: StubAudioOutputInfo(channels: 6),
            connectionsStore: connectionsStore,
            libraryStore: libraryStore,
            onSwapCommandControlChanged: { swapEvents.append(($0, $1)) }
        )

        var pcOverride = StreamSettingsOverride()
        pcOverride.refresh = .hz120
        coordinator.setPcStreamOverride(pcOverride, for: "pc-1")
        XCTAssertEqual(connectionsStore.streamOverridesRevision, 1)
        XCTAssertEqual(libraryStore.overridesRevision, 1)
        XCTAssertEqual(coordinator.resolvedStreamSettings(for: "pc-1").refresh, .hz120)

        var appOverride = StreamSettingsOverride()
        appOverride.codec = .h264
        coordinator.setAppStreamOverride(appOverride, for: "pc-1", appId: "game-1")
        XCTAssertEqual(connectionsStore.streamOverridesRevision, 2)
        XCTAssertEqual(libraryStore.overridesRevision, 2)
        let resolved = coordinator.resolvedStreamSettings(for: "pc-1", appId: "game-1")
        XCTAssertEqual(resolved.refresh, .hz120)
        XCTAssertEqual(resolved.codec, .h264)

        coordinator.setSwapCommandControl(true, for: "pc-1")
        XCTAssertTrue(coordinator.swapCommandControl(for: "pc-1"))
        XCTAssertEqual(swapEvents.count, 1)
        XCTAssertEqual(swapEvents.first?.0, "pc-1")
        XCTAssertEqual(swapEvents.first?.1, true)
    }

    // MARK: - WakeOnLanCoordinator (injected WakePacketSending + ManualClock + ManualTicker)

    @MainActor
    private struct WakeRig {
        let coordinator: WakeOnLanCoordinator
        let connections: ConnectionsStore
        let sender: RecordingWakeSender
        let ticker: ManualTicker

        /// The PC as the hub lists it. With no address the poll probes nothing: it only reads this.
        func list(_ live: LinkState, address: String = "") {
            connections.connections = [ConnectionSummary(
                id: "pc-wol",
                name: "Living Room",
                address: address,
                live: live,
                boundSlotId: nil,
                macAddress: "AA:BB:CC:DD:EE:FF"
            )]
        }

        /// Moves the ticker `times` over, the wake task taking its turn before and after each move.
        func poll(_ times: Int, every seconds: TimeInterval) async {
            for _ in 0 ..< times {
                await Task.yield()
                ticker.advance(by: seconds)
            }
            await Task.yield()
        }
    }

    private func makeWakeRig() -> WakeRig {
        let store = ConnectionStore(defaults: defaults, keyStore: InMemoryKeyStore())
        let wifi = WifiConnectionManager(store: store, discovery: Self.inertDiscovery)
        let moonlight = MoonlightConnectionManager(
            store: MoonlightHostStore(defaults: defaults),
            gateway: MoonlightGateway(identity: nil, pins: store.pinVault),
            identity: nil,
            discover: { [] }
        )
        let clock = ManualClock()
        let ticker = ManualTicker(clock: clock)
        let connections = ConnectionsStore()
        let sender = RecordingWakeSender()
        let coordinator = WakeOnLanCoordinator(
            store: store,
            hub: ConnectionHub(wifi: wifi, store: store, moonlight: moonlight, ticker: ticker),
            wifi: wifi,
            moonlight: moonlight,
            screen: ScreenCoordinator(wifi: wifi, restGateway: FakeScreenRestGateway(), clock: clock, ticker: ticker),
            connectionsStore: connections,
            wakeSender: sender,
            clock: clock,
            ticker: ticker
        )
        return WakeRig(coordinator: coordinator, connections: connections, sender: sender, ticker: ticker)
    }

    func testWakeOnLanSendsMagicPacketAndQueuesPendingAppWithoutRealTimers() {
        let rig = makeWakeRig()
        let coordinator = rig.coordinator
        rig.list(.saved, address: "192.168.1.44")

        coordinator.wakePc(connectionId: "pc-wol", thenPlayAppId: "desktop")
        XCTAssertEqual(rig.sender.packets.count, 1)
        XCTAssertEqual(rig.sender.packets.first?.mac, "AA:BB:CC:DD:EE:FF")
        XCTAssertEqual(rig.sender.packets.first?.ip, "192.168.1.44")
        XCTAssertTrue(rig.connections.wake.wakingIds.contains("pc-wol"))
        XCTAssertEqual(coordinator.pendingWakeAppByConnection["pc-wol"], "desktop")

        // Second Wake-and-Play press coalesces the pending app without duplicating the UDP packet.
        coordinator.wakePc(connectionId: "pc-wol", thenPlayAppId: "steam-bp")
        XCTAssertEqual(rig.sender.packets.count, 1)
        XCTAssertEqual(coordinator.pendingWakeAppByConnection["pc-wol"], "steam-bp")

        coordinator.wakeTasks["pc-wol"]?.cancel()
    }

    func testAWakePollsAndWaitsForTheLinkOnTheInjectedTicker() async {
        let rig = makeWakeRig()
        rig.list(.saved)
        var reconnected: [String] = []
        var launched: [String] = []
        rig.coordinator.onReconnect = { reconnected.append($0) }
        rig.coordinator.onLaunchPlayAppNow = { launched.append("\($0) \($1)") }

        rig.coordinator.wakePc(connectionId: "pc-wol", thenPlayAppId: "desktop")
        await rig.poll(2, every: 1)
        XCTAssertEqual(rig.connections.wake.wakingIds, ["pc-wol"], "every poll so far found it asleep")
        rig.list(.connected)
        await rig.poll(1, every: 1)
        XCTAssertEqual(rig.connections.wake.wakingIds, [])
        XCTAssertEqual(reconnected, ["pc-wol"])
        await rig.poll(49, every: 0.2)
        XCTAssertEqual(launched, [], "the app waits for the link")
        await rig.poll(2, every: 0.2)
        XCTAssertEqual(launched, ["pc-wol desktop"], "and starts after ten seconds without one")
        rig.coordinator.cancelAll()
    }

    func testAWakeNobodyAnswersFailsAfterThirtyFivePolls() async {
        let rig = makeWakeRig()
        rig.list(.saved)
        rig.coordinator.wakePc(connectionId: "pc-wol")
        await rig.poll(34, every: 1)
        XCTAssertEqual(rig.connections.wake.failedIds, [])
        await rig.poll(1, every: 1)
        XCTAssertEqual(rig.connections.wake.failedIds, ["pc-wol"])
        rig.coordinator.cancelAll()
    }

    // MARK: - GameLibraryCoordinator (FakeScreenRestGateway, 0 sockets)

    func testGameLibraryLoadsFromFakeRestGatewayAndClearsHost() async {
        let store = ConnectionStore(defaults: defaults, keyStore: InMemoryKeyStore())
        let wifi = WifiConnectionManager(store: store, discovery: Self.inertDiscovery)
        let gateway = FakeScreenRestGateway()
        let app = ScreenApp(id: "steam", kind: .steamBigPicture, name: "Steam", running: false)
        gateway.libraryResult = (response: ScreenLibraryResponse(epoch: 1, apps: [app]), etag: "\"v1\"", notModified: false)
        let screen = ScreenCoordinator(wifi: wifi, restGateway: gateway, ticker: ManualTicker())
        let moonlight = MoonlightConnectionManager(
            store: MoonlightHostStore(defaults: defaults),
            gateway: MoonlightGateway(identity: nil, pins: store.pinVault),
            identity: nil,
            discover: { [] }
        )
        let metadataFile = FileManager.default.temporaryDirectory.appendingPathComponent("dish-lib-test-\(UUID().uuidString).json")
        let metadataStore = LibraryMetadataStore(fileURL: metadataFile)
        let libraryStore = LibraryStore()
        let coordinator = GameLibraryCoordinator(
            screen: screen,
            moonlight: moonlight,
            metadataStore: metadataStore,
            libraryStore: libraryStore
        )

        coordinator.loadAppLibrary(connectionId: "pc-lib")
        for _ in 0 ..< 400 where libraryStore.scanningConnectionIds.contains("pc-lib") {
            try? await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(libraryStore.appsByConnection["pc-lib"]?.map(\.id), ["steam"])
        XCTAssertFalse(libraryStore.scanningConnectionIds.contains("pc-lib"))

        coordinator.clearHost("pc-lib")
        XCTAssertNil(libraryStore.appsByConnection["pc-lib"])
    }

    // MARK: - SetupWizardCoordinator (direct state machine + store sync)

    func testSetupWizardProjectsStateIntoConnectionsStore() {
        let store = ConnectionStore(defaults: defaults, keyStore: InMemoryKeyStore())
        let wifi = WifiConnectionManager(store: store, discovery: Self.inertDiscovery)
        let moonlight = MoonlightConnectionManager(
            store: MoonlightHostStore(defaults: defaults),
            gateway: MoonlightGateway(identity: nil, pins: store.pinVault),
            identity: nil,
            discover: { [] }
        )
        let hub = ConnectionHub(wifi: wifi, store: store, moonlight: moonlight, ticker: ManualTicker())
        let input = GameControllerInput(ticker: ManualTicker())
        let connectionsStore = ConnectionsStore()
        let coordinator = SetupWizardCoordinator(input: input, hub: hub, connectionsStore: connectionsStore)

        coordinator.startSetup(seed: nil as String?)
        XCTAssertNotNil(connectionsStore.setupPageFacts.setup)
        XCTAssertEqual(connectionsStore.setupPageFacts.setup?.step, .input)

        coordinator.endSetup()
        XCTAssertNil(connectionsStore.setupPageFacts.setup)
    }

    // MARK: - AppLifecycleCoordinator (300 ms display metrics debounce via ManualTicker)

    func testLifecycleDebouncesDisplayMetricsViaManualTicker() {
        let clock = ManualClock()
        let ticker = ManualTicker(clock: clock)
        let container = AppContainer(
            store: ConnectionStore(defaults: defaults, keyStore: InMemoryKeyStore()),
            defaults: defaults,
            discovery: Self.inertDiscovery,
            clock: clock,
            ticker: ticker
        )
        let metrics1 = ScreenDisplayMetrics(width: 2560, height: 1440, refreshHz: 120, supportsHdr10: true, isHdrCurrentlyActive: true)
        let metrics2 = ScreenDisplayMetrics(width: 3840, height: 2160, refreshHz: 60, supportsHdr10: true, isHdrCurrentlyActive: false)

        let baseline = ticker.activeCount

        // When no play window is open, display metrics update immediately with zero debounce timer.
        container.updateDisplayMetrics(metrics1)
        XCTAssertEqual(container.settings.displayMetrics, metrics1)
        XCTAssertEqual(ticker.activeCount, baseline)

        // With an active play window using .auto settings, metric changes debounce live reconfigure by 300 ms.
        container.runtime.screen.mutatePlayWindow {
            $0.isOpen = true
            $0.connectionId = "pc-1"
            $0.quickSettings = StreamQuickSettings()
        }
        container.updateDisplayMetrics(metrics2)
        XCTAssertEqual(container.settings.displayMetrics, metrics2)
        XCTAssertEqual(ticker.activeCount, baseline + 1, "active play window schedules 300 ms live-reconfigure debounce")
        ticker.advance(by: 0.15)
        XCTAssertEqual(ticker.activeCount, baseline + 1, "timer has not fired before 300 ms")

        // A second metric change cancels and resets the 300 ms debounce window.
        container.updateDisplayMetrics(metrics1)
        XCTAssertEqual(container.settings.displayMetrics, metrics1)
        XCTAssertEqual(ticker.activeCount, baseline + 1)
        ticker.advance(by: 0.2)
        XCTAssertEqual(ticker.activeCount, baseline + 1, "superseded timer resets debounce window past original 300 ms")
        ticker.advance(by: 0.15)
        XCTAssertEqual(ticker.activeCount, baseline, "debounced live reconfigure fires at 300 ms on ManualTicker")
        container.shutdown()
    }

    // MARK: - AppContainer Retain-Cycle & Deallocation Proof

    func testAppContainerDeallocatesCleanlyAfterShutdown() async {
        weak var weakContainer: AppContainer?
        weak var weakScreen: ScreenCoordinator?
        weak var weakPlayInput: PlayInputCoordinator?
        weak var weakStreamSettings: StreamSettingsCoordinator?
        do {
            let container = AppContainer(
                store: ConnectionStore(defaults: defaults, keyStore: InMemoryKeyStore()),
                defaults: defaults,
                discovery: Self.inertDiscovery
            )
            weakContainer = container
            weakScreen = container.runtime.screen
            weakPlayInput = container.coordinators.playInput
            weakStreamSettings = container.coordinators.streamSettings
            container.shutdown()
        }
        for _ in 0 ..< 50 where weakContainer != nil {
            try? await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertNil(weakContainer, "AppContainer must deallocate without retain cycles after shutdown()")
        XCTAssertNil(weakScreen, "ScreenCoordinator must deallocate with AppContainer")
        XCTAssertNil(weakPlayInput, "PlayInputCoordinator must deallocate without StreamSettings cycle")
        XCTAssertNil(weakStreamSettings, "StreamSettingsCoordinator must deallocate with AppContainer")
    }
}

private struct StubHardwareCaps: HardwareCapabilitiesProviding {
    let av1: Bool

    func supportsAv1HardwareDecode() -> Bool {
        av1
    }
}

private struct StubAudioOutputInfo: AudioOutputInfoProviding {
    let channels: Int

    func currentOutputDeviceInfo() -> ScreenOutputDeviceInfo {
        ScreenOutputDeviceInfo(maxChannels: channels)
    }

    func maxOutputChannels() -> Int {
        channels
    }
}

private final class RecordingWakeSender: WakePacketSending, Sendable {
    private let box = TestLockedBox<[(mac: String, ip: String)]>([], name: "test.wake.sender")

    var packets: [(mac: String, ip: String)] {
        box.get()
    }

    @discardableResult
    func sendMagicPacket(macAddress: String, ipAddress: String) -> Bool {
        box.mutate { $0.append((macAddress, ipAddress)) }
        return true
    }
}
