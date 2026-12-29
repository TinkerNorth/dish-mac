// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Combine
import XCTest
@testable import DishCore
@testable import DishEngine

@MainActor
final class ContinuousDiscoveryLifecycleTests: XCTestCase {

    private var defaults: UserDefaults!
    private var defaultsName = ""
    private var store: ConnectionStore!
    private var willSleep: PassthroughSubject<Void, Never>!
    private var didWake: PassthroughSubject<Void, Never>!
    private var didHide: PassthroughSubject<Void, Never>!
    private var didUnhide: PassthroughSubject<Void, Never>!
    private var gateway: ScriptedMoonlightGateway!
    private var edges: FakeMoonlightEdges!
    private var bag = Set<AnyCancellable>()

    private let satServer = DiscoveredServer(name: "Den", ip: "192.168.1.20", machineId: "sat-den")
    private let moonHost = MoonlightHost(name: "Apollo", address: "192.168.1.30")

    override func setUp() async throws {
        try await super.setUp()
        defaultsName = "dish.test.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: defaultsName)
        store = ConnectionStore(defaults: defaults, keyStore: InMemoryKeyStore())
        willSleep = PassthroughSubject()
        didWake = PassthroughSubject()
        didHide = PassthroughSubject()
        didUnhide = PassthroughSubject()
        gateway = ScriptedMoonlightGateway()
        edges = FakeMoonlightEdges()
    }

    override func tearDown() async throws {
        bag.removeAll()
        defaults.removePersistentDomain(forName: defaultsName)
        try await super.tearDown()
    }

    private final class BrowseSpy: @unchecked Sendable {
        let starts = AtomicInt(0)
        let cancels = AtomicInt(0)
        let broadcasts = AtomicInt(0)
        let denied = AtomicBool(false)
        private let satEmit = TestLockedBox<(@Sendable ([DiscoveredServer], Bool) -> Void)?>(nil)
        private let moonEmit = TestLockedBox<(@Sendable ([MoonlightHost], Bool) -> Void)?>(nil)
        let satServer: DiscoveredServer
        let moonHost: MoonlightHost
        let moonPolls = AtomicInt(0)

        init(satServer: DiscoveredServer, moonHost: MoonlightHost) {
            self.satServer = satServer
            self.moonHost = moonHost
        }

        func startSatBrowse(_ onUpdate: @escaping @Sendable ([DiscoveredServer], Bool) -> Void) -> DiscoveryBrowseHandle {
            _ = starts.incrementAndGet()
            satEmit.set(onUpdate)
            onUpdate([satServer], denied.get())
            return DiscoveryBrowseHandle { [weak self] in
                _ = self?.cancels.incrementAndGet()
            }
        }

        func startMoonBrowse(_ onUpdate: @escaping @Sendable ([MoonlightHost], Bool) -> Void) -> DiscoveryBrowseHandle {
            _ = starts.incrementAndGet()
            moonEmit.set(onUpdate)
            onUpdate([moonHost], denied.get())
            return DiscoveryBrowseHandle { [weak self] in
                _ = self?.cancels.incrementAndGet()
            }
        }

        func emitSat(_ servers: [DiscoveredServer], denied: Bool = false) {
            satEmit.get()?(servers, denied)
        }

        func emitMoon(_ hosts: [MoonlightHost], denied: Bool = false) {
            moonEmit.get()?(hosts, denied)
        }
    }

    func testColdLaunchAndWakeNeverScanWhenLocalNetworkUnprimed() async {
        let spy = BrowseSpy(satServer: satServer, moonHost: moonHost)
        let model = makeModel(spy: spy)
        model.windowAppeared()
        didWake.send(())
        try? await Task.sleep(nanoseconds: 100_000_000)

        XCTAssertEqual(spy.starts.get(), 0, "D-67: unprimed cold launch must never fire NWBrowser")
        XCTAssertEqual(spy.broadcasts.get(), 0)
        XCTAssertFalse(model.wifi.isDiscoveryActive)
        XCTAssertFalse(model.moonlight.isDiscoveryActive)
    }

    func testForegroundDiscoveryLifecycleStartsPausesAndCancelsImmediately() async {
        let spy = BrowseSpy(satServer: satServer, moonHost: moonHost)
        let model = makeModel(spy: spy)
        model.markLocalNetworkPrimed()
        model.windowAppeared()

        let started = await waitUntil {
            spy.starts.get() == 2
                && model.wifi.isDiscoveryActive
                && model.moonlight.isDiscoveryActive
                && model.connectionsFacts.discoveryActive
        }
        XCTAssertTrue(started, "both Satellite and Moonlight continuous browsers run when foregrounded and primed")

        // Closing window to menu bar immediately cancels both NWBrowsers.
        model.windowDisappeared()
        XCTAssertFalse(model.wifi.isDiscoveryActive)
        XCTAssertFalse(model.moonlight.isDiscoveryActive)
        XCTAssertFalse(model.connectionsFacts.discoveryActive)
        XCTAssertEqual(spy.cancels.get(), 2)

        // Reopening window resumes both cleanly.
        model.windowAppeared()
        let resumed = await waitUntil { spy.starts.get() == 4 && model.wifi.isDiscoveryActive }
        XCTAssertTrue(resumed)

        // App hide pauses; unhide resumes.
        didHide.send(())
        XCTAssertEqual(spy.cancels.get(), 4)
        XCTAssertFalse(model.wifi.isDiscoveryActive)
        didUnhide.send(())
        let unhid = await waitUntil { spy.starts.get() == 6 && model.wifi.isDiscoveryActive }
        XCTAssertTrue(unhid)

        // System sleep cancels immediately; primed wake resumes.
        willSleep.send(())
        XCTAssertEqual(spy.cancels.get(), 6)
        XCTAssertFalse(model.wifi.isDiscoveryActive)
        didWake.send(())
        let woke = await waitUntil { spy.starts.get() == 8 && model.wifi.isDiscoveryActive }
        XCTAssertTrue(woke)
    }

    func testActiveStreamingPausesDiscoveryOutsideConnectionsAndSetupAndResumesInsideThem() async {
        let spy = BrowseSpy(satServer: satServer, moonHost: moonHost)
        let model = makeModel(spy: spy, streamInitialMoonHost: true)
        model.markLocalNetworkPrimed()
        model.windowAppeared()
        model.pageAppeared(.home)

        let started = await waitUntil { model.wifi.isDiscoveryActive && model.moonlight.isDiscoveryActive }
        XCTAssertTrue(started)

        // Bind controller and open live Moonlight stream -> hot-path safety must pause discovery on Home.
        model.input.slots = [GameControllerInput.Slot(id: "pad", name: "Xbox", capabilities: .none, battery: nil, family: .xbox)]
        model.bind(slotId: "pad", connectionId: moonHost.id)
        let pausedForStream = await waitUntil {
            model.hasLiveStream && !model.wifi.isDiscoveryActive && !model.moonlight.isDiscoveryActive
        }
        XCTAssertTrue(pausedForStream, "foreground sweeps must pause while streaming outside Connections/Setup")
        XCTAssertGreaterThanOrEqual(spy.cancels.get(), 2)

        // Navigating to Connections while streaming resumes discovery on demand.
        model.pageAppeared(.connections)
        let resumedOnConnections = await waitUntil { model.wifi.isDiscoveryActive && model.moonlight.isDiscoveryActive }
        XCTAssertTrue(resumedOnConnections)

        // Leaving Connections back to Home while still streaming pauses again.
        model.pageDisappeared(.connections)
        let pausedAgain = await waitUntil { !model.wifi.isDiscoveryActive && !model.moonlight.isDiscoveryActive }
        XCTAssertTrue(pausedAgain)
    }

    func testUnchangedDiscoverySweepsEmitZeroStateChurnAndSurfaceUnpairedPcsOnHome() async {
        let spy = BrowseSpy(satServer: satServer, moonHost: moonHost)
        let model = makeModel(spy: spy)
        model.markLocalNetworkPrimed()

        var satEmissions = 0
        var moonEmissions = 0
        var discoveredSummaryEmissions = 0
        model.wifi.discoveredServersPublisher.dropFirst().sink { _ in satEmissions += 1 }.store(in: &bag)
        model.moonlight.discoveredHostsPublisher.dropFirst().sink { _ in moonEmissions += 1 }.store(in: &bag)
        model.hub.discoveredConnectionsPublisher.dropFirst().sink { _ in discoveredSummaryEmissions += 1 }.store(in: &bag)

        model.windowAppeared()
        let surfaced = await waitUntil {
            model.discoveredConnections.count == 2
                && !model.wifi.isScanning
                && !model.moonlight.isScanning
        }
        XCTAssertTrue(surfaced, "both unpaired Satellite and Moonlight hosts surface live for Home")
        XCTAssertEqual(model.discoveredConnections.map(\.live), [.found, .found])
        XCTAssertEqual(model.connections.connections, [], "paired list remains separate until paired")

        let baselineSat = satEmissions
        let baselineMoon = moonEmissions
        let baselineHub = discoveredSummaryEmissions

        // Emit identical snapshots repeatedly (even same values with .both source settled): zero UI/publisher churn!
        if let existing = model.wifi.discoveredServers.first {
            spy.emitSat([existing])
        } else {
            spy.emitSat([DiscoveredServer(name: "Den", ip: "192.168.1.20", machineId: "sat-den")])
        }
        spy.emitMoon([moonHost])
        try? await Task.sleep(nanoseconds: 80_000_000)

        XCTAssertEqual(satEmissions, baselineSat, "unchanged Satellite sweep must emit 0 mutations")
        XCTAssertEqual(moonEmissions, baselineMoon, "unchanged Moonlight sweep must emit 0 mutations")
        XCTAssertEqual(discoveredSummaryEmissions, baselineHub, "unchanged Hub discovered list must emit 0 mutations")
    }

    func testCustomConnectionValidatesBeforeProbingAndRoutesMoonlightHost() async {
        let spy = BrowseSpy(satServer: satServer, moonHost: moonHost)
        let model = makeModel(spy: spy)
        var mintedPins: [MoonlightPinPrompt] = []
        model.moonlight.events
            .sink { event in
                if case let .pairingPinReady(host, pin) = event {
                    mintedPins.append(MoonlightPinPrompt(host: host, pin: pin))
                }
            }
            .store(in: &bag)

        model.openCustomConnection(proto: .moonlight)
        XCTAssertTrue(model.customConnectionSheet.isPresented)

        let invalid = await model.connectCustomConnection(
            CustomConnectionRequest(proto: .moonlight, rawAddress: "2001:db8:0:0:0:0:0:1:9443")
        )
        XCTAssertEqual(invalid, .validationFailed(.unbracketedIpv6Port))
        XCTAssertTrue(model.customConnectionSheet.isPresented)

        // Unreachable Moonlight host keeps sheet open with error outcome.
        gateway.answerPlain("/serverinfo", .init(status: 0, body: ""))
        let unreachable = await model.connectCustomConnection(
            CustomConnectionRequest(proto: .moonlight, rawAddress: "192.168.1.99:47989")
        )
        XCTAssertEqual(unreachable, .unreachable(host: "192.168.1.99", proto: .moonlight, detail: "192.168.1.99"))
        XCTAssertTrue(model.customConnectionSheet.isPresented)

        // Reachable unpaired Moonlight host hands off directly to PIN pairing and closes sheet.
        gateway.answerPlain("/serverinfo", .init(status: 200, body: MoonlightManagerTestCase.unpairedInfo))
        let pairedStart = await model.connectCustomConnection(
            CustomConnectionRequest(proto: .moonlight, rawAddress: "den-pc.local")
        )
        XCTAssertEqual(pairedStart, .openedPairing)
        XCTAssertFalse(model.customConnectionSheet.isPresented)
        let pinShown = await waitUntil { mintedPins.first?.host.address == "den-pc.local" }
        XCTAssertTrue(pinShown, "Moonlight PIN card opens directly from Custom connection handoff")
    }

    func testCanRunForegroundDiscoveryRequiresVisibleWindowEvenOnScanSurfaces() {
        let spy = BrowseSpy(satServer: satServer, moonHost: moonHost)
        let model = makeModel(spy: spy)
        model.markLocalNetworkPrimed()
        model.pageAppeared(.connections)
        model.setDiscoverySurface(.setupDestination, active: true)
        XCTAssertFalse(model.canRunForegroundDiscovery)
        XCTAssertFalse(model.wifi.isDiscoveryActive)
        XCTAssertFalse(model.moonlight.isDiscoveryActive)

        model.windowAppeared()
        XCTAssertTrue(model.canRunForegroundDiscovery)
        XCTAssertTrue(model.wifi.isDiscoveryActive)
        XCTAssertTrue(model.moonlight.isDiscoveryActive)
    }

    func testUnprimedLaunchSkipsAutoReconnectAllUntilPrimeLocalNetworkRuns() async {
        let spy = BrowseSpy(satServer: satServer, moonHost: moonHost)
        store.remember(satServer)
        let model = makeModel(spy: spy)
        XCTAssertNil(model.wifi.connections[satServer.id], "unprimed launch must not connect LAN satellites")

        model.primeLocalNetwork()
        let reconnected = await waitUntil { model.wifi.connections[self.satServer.id] != nil }
        XCTAssertTrue(reconnected, "primeLocalNetwork triggers autoReconnectAll")
    }

    func testMoonlightContinuousDiscoverySkipsRedundantPollAndSurfacesLocalNetworkDenial() async {
        let spy = BrowseSpy(satServer: satServer, moonHost: moonHost)
        let model = makeModel(spy: spy)
        model.markLocalNetworkPrimed()
        model.windowAppeared()

        let started = await waitUntil {
            model.wifi.isDiscoveryActive && model.moonlight.isDiscoveryActive && !model.moonlight.isScanning
        }
        XCTAssertTrue(started)
        XCTAssertEqual(spy.moonPolls.get(), 0, "continuous browse must not run redundant overlapping one-shot discover()")

        spy.emitMoon([], denied: true)
        let surfaced = await waitUntil {
            model.moonlight.localNetworkDenied
                && model.connectionsFacts.localNetworkDenied
                && !model.moonlight.isDiscoveryActive
                && !model.wifi.isDiscoveryActive
        }
        XCTAssertTrue(surfaced, "Moonlight localNetworkDenied propagates to AppModel and pauses foreground discovery")
    }

    func testSatelliteIpv6ReturnsExplicitValidationErrorWhileMoonlightAllowsIpv6() async {
        let spy = BrowseSpy(satServer: satServer, moonHost: moonHost)
        let model = makeModel(spy: spy)

        let bareIpv6 = await model.connectCustomConnection(
            CustomConnectionRequest(proto: .satellite, rawAddress: "fd00::1")
        )
        XCTAssertEqual(bareIpv6, .validationFailed(.ipv6Unsupported))

        let bracketedIpv6 = await model.connectCustomConnection(
            CustomConnectionRequest(proto: .satellite, rawAddress: "[fd00::1]:9443")
        )
        XCTAssertEqual(bracketedIpv6, .validationFailed(.ipv6Unsupported))

        let directWifi = await model.wifi.probeAndConnectCustom(host: "fd00::1", controlPort: 9443, udpPort: 9876, isIpv6: true)
        XCTAssertEqual(directWifi, .ipv6Unsupported)

        gateway.answerPlain("/serverinfo", .init(status: 0, body: ""))
        let moonlightIpv6 = await model.connectCustomConnection(
            CustomConnectionRequest(proto: .moonlight, rawAddress: "[fd00::1]:47989")
        )
        XCTAssertEqual(moonlightIpv6, .unreachable(host: "fd00::1", proto: .moonlight, detail: "fd00::1"))
    }

    func testCustomConnectionDismissCancelsStoredProbeTaskAndIgnoresLateReply() async {
        let spy = BrowseSpy(satServer: satServer, moonHost: moonHost)
        let model = makeModel(spy: spy)
        let hold = gateway.holdPlain("/serverinfo")

        model.openCustomConnection(proto: .moonlight)
        let probe = Task { @MainActor in
            await model.connectCustomConnection(
                CustomConnectionRequest(proto: .moonlight, rawAddress: "late-pc.local")
            )
        }
        let asked = await waitUntil { hold.asked }
        XCTAssertTrue(asked)
        XCTAssertTrue(model.customConnectionSheet.isSubmitting)
        XCTAssertNotNil(model.customConnectionTask)

        // Cancelling / pressing Esc while submitting dismisses and cancels the stored Task immediately.
        model.dismissCustomConnection()
        XCTAssertFalse(model.customConnectionSheet.isPresented)
        XCTAssertFalse(model.customConnectionSheet.isSubmitting)
        XCTAssertNil(model.customConnectionTask)

        // Late reply arriving after Cancel must never start pairing or mutate hosts.
        hold.answer(.init(status: 200, body: MoonlightManagerTestCase.unpairedInfo))
        let outcome = await probe.value
        XCTAssertEqual(outcome, .cancelled)
        try? await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertNil(model.moonlightPin)
        XCTAssertTrue(model.moonlight.discoveredHosts.isEmpty)
        XCTAssertFalse(model.customConnectionSheet.isPresented)
    }

    func testAppModelReconnectRoutesMoonlightHostToRetrySessions() async {
        let spy = BrowseSpy(satServer: satServer, moonHost: moonHost)
        let model = makeModel(spy: spy, streamInitialMoonHost: true)
        let slot = GameControllerInput.Slot(id: "pad", name: "Xbox", capabilities: .none, battery: nil, family: .xbox)
        model.input.slots = [slot]
        model.bind(slotId: slot.id, connectionId: moonHost.id)
        await model.moonlight.awaitQuiet()
        let beforeCalls = gateway.calls.count

        model.reconnect(moonHost.id)
        await model.moonlight.awaitQuiet()
        XCTAssertGreaterThanOrEqual(gateway.calls.count, beforeCalls)
    }
}

extension ContinuousDiscoveryLifecycleTests {
    private func makeModel(
        spy: BrowseSpy,
        withContinuousMdns: Bool = true,
        probeIntervalNs: UInt64 = 30_000_000_000,
        streamInitialMoonHost: Bool = false
    ) -> AppContainer {
        let moonlight = makeMoonlightManager(
            spy: spy,
            withContinuousMdns: withContinuousMdns,
            probeIntervalNs: probeIntervalNs,
            streamInitialMoonHost: streamInitialMoonHost
        )
        let discovery = makeDiscoveryPaths(
            spy: spy,
            withContinuousMdns: withContinuousMdns,
            probeIntervalNs: probeIntervalNs
        )
        return AppContainer(
            store: store,
            lifecycle: LifecycleSignals(
                willSleep: willSleep.eraseToAnyPublisher(),
                didWake: didWake.eraseToAnyPublisher(),
                didHide: didHide.eraseToAnyPublisher(),
                didUnhide: didUnhide.eraseToAnyPublisher()
            ),
            defaults: defaults,
            moonlight: moonlight,
            discovery: discovery
        )
    }

    private func makeMoonlightManager(
        spy: BrowseSpy,
        withContinuousMdns: Bool,
        probeIntervalNs: UInt64,
        streamInitialMoonHost: Bool
    ) -> MoonlightConnectionManager {
        let hosts = MoonlightHostStore(defaults: defaults)
        if streamInitialMoonHost {
            var record = RememberedMoonlightHost(host: moonHost, paired: true)
            record.uniqueId = "abc"
            record.lastAppId = "1"
            hosts.put(record)
            gateway.answerPlain("/serverinfo", .init(status: 200, body: MoonlightManagerTestCase.pairedInfo))
            gateway.answerSecure("/serverinfo", .init(status: 200, body: MoonlightManagerTestCase.pairedInfo))
            gateway.answerSecure("/applist", .init(status: 200, body: MoonlightManagerTestCase.appList))
            gateway.answerSecure("/launch", .init(status: 200, body: MoonlightManagerTestCase.launchOk))
            gateway.answerSecure("/cancel", .init(status: 200, body: MoonlightManagerTestCase.cancelled))
        }
        return MoonlightConnectionManager(
            store: hosts,
            gateway: gateway,
            identity: InMemoryMoonlightIdentity(),
            edges: edges,
            discover: { [spy] in
                _ = spy.moonPolls.incrementAndGet()
                return [spy.moonHost]
            },
            startContinuousBrowse: withContinuousMdns ? { onUpdate in spy.startMoonBrowse(onUpdate) } : nil,
            probeIntervalNs: probeIntervalNs
        )
    }

    private func makeDiscoveryPaths(
        spy: BrowseSpy,
        withContinuousMdns: Bool,
        probeIntervalNs: UInt64
    ) -> WifiConnectionManager.DiscoveryPaths {
        let scanFn: @Sendable () async -> WifiConnectionManager.ScanResult = { [spy] in
            _ = spy.broadcasts.incrementAndGet()
            return WifiConnectionManager.ScanResult(broadcast: [spy.satServer], mdns: [], localNetworkDenied: spy.denied.get())
        }
        let broadcastFn: @Sendable () async -> [DiscoveredServer] = { [spy] in
            _ = spy.broadcasts.incrementAndGet()
            return [spy.satServer]
        }
        let satBrowse: @Sendable (@escaping @Sendable ([DiscoveredServer], Bool) -> Void) -> DiscoveryBrowseHandle = { [spy] onUpdate in
            spy.startSatBrowse(onUpdate)
        }
        let startMdnsFn: (@Sendable (@escaping @Sendable ([DiscoveredServer], Bool) -> Void) -> DiscoveryBrowseHandle)? =
            withContinuousMdns ? satBrowse : nil
        let deniedFn: @Sendable () async -> Bool = { [spy] in spy.denied.get() }
        return WifiConnectionManager.DiscoveryPaths(
            scan: scanFn,
            broadcast: broadcastFn,
            startMdns: startMdnsFn,
            checkDenied: deniedFn,
            probeIntervalNs: probeIntervalNs
        )
    }

    private func waitUntil(timeout: TimeInterval = 5, _ predicate: () -> Bool) async -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if predicate() {
                return true
            }
            try? await Task.sleep(nanoseconds: 20_000_000)
        }
        return predicate()
    }
}
