// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Combine
import XCTest
@testable import DishCore
@testable import DishEngine

/// D-84.1: `didBecomeActive` automatically re-checks TCC Input Monitoring (claiming granted opt-in pads)
/// and Local Network denial recovery (resuming discovery once OS permission is granted).
@MainActor
final class AppModelActivationRecoveryTests: XCTestCase {

    private var defaults: UserDefaults!
    private var defaultsName = ""
    private var store: ConnectionStore!

    override func setUp() async throws {
        try await super.setUp()
        defaultsName = "dish.test.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: defaultsName)
        store = ConnectionStore(defaults: defaults, keyStore: InMemoryKeyStore())
    }

    override func tearDown() async throws {
        defaults.removePersistentDomain(forName: defaultsName)
        try await super.tearDown()
    }

    func testDidBecomeActiveRechecksInputMonitoringAndClaimsGrantedPad() async throws {
        let fakeReader = FakeHidPadReader()
        let activeSubject = PassthroughSubject<Void, Never>()
        let isolated = AppContainer(
            store: store,
            lifecycle: LifecycleSignals(
                willSleep: Empty().eraseToAnyPublisher(),
                didWake: Empty().eraseToAnyPublisher(),
                didBecomeActive: activeSubject.eraseToAnyPublisher()
            ),
            defaults: defaults,
            moonlight: MoonlightConnectionManager(
                store: MoonlightHostStore(defaults: defaults),
                gateway: ScriptedMoonlightGateway(),
                identity: nil,
                edges: FakeMoonlightEdges()
            ),
            hidPads: fakeReader,
            discovery: WifiConnectionManager.DiscoveryPaths {
                WifiConnectionManager.ScanResult(broadcast: [], mdns: [])
            }
        )
        let wiring = try XCTUnwrap(fakeReader.wiring)
        let props = DirectFixtures.valveProperties(productId: 0x1302, interfaceNumber: nil, requiresInputMonitoring: true)
        let candidate = try DirectFixtures.candidate(props)
        let lane = DirectFixtures.lane(candidate, slotId: "hid:28de:1302", wiring: wiring)
        isolated.input.paths.hidPadArrived(HidPadArrival(slotId: "hid:28de:1302", lane: lane, probe: GameControllerProbe { false }))
        let arrived = await waitUntil { !isolated.directOfferFacts.isEmpty }
        XCTAssertTrue(arrived)

        XCTAssertTrue(isolated.pickInputPath(slotId: "hid:28de:1302", .direct))
        isolated.input.paths.claimRefused("hid:28de:1302", .inputMonitoring)
        XCTAssertEqual(isolated.directOfferFacts.first?.standing, .refused(.inputMonitoring))
        XCTAssertEqual(fakeReader.claims, [.claim("hid:28de:1302")])

        fakeReader.setInputMonitoringAccess(.denied)
        activeSubject.send(())
        XCTAssertEqual(fakeReader.accessChecks, 1)
        XCTAssertEqual(fakeReader.claims, [.claim("hid:28de:1302")], "denied keeps the offer blocked")

        fakeReader.setInputMonitoringAccess(.granted)
        activeSubject.send(())
        XCTAssertEqual(fakeReader.accessChecks, 2)
        XCTAssertEqual(fakeReader.claims, [.claim("hid:28de:1302"), .claim("hid:28de:1302")])
        XCTAssertEqual(isolated.directOfferFacts, [], "granted re-claim clears the Input Monitoring refusal")
    }

    func testDidBecomeActiveRechecksLocalNetworkDenialAndResumesDiscoveryOnceGranted() async {
        let denied = AtomicBool(true)
        let activeSubject = PassthroughSubject<Void, Never>()
        let model = AppContainer(
            store: store,
            lifecycle: LifecycleSignals(
                willSleep: Empty().eraseToAnyPublisher(),
                didWake: Empty().eraseToAnyPublisher(),
                didBecomeActive: activeSubject.eraseToAnyPublisher()
            ),
            defaults: defaults,
            moonlight: MoonlightConnectionManager(
                store: MoonlightHostStore(defaults: defaults),
                gateway: ScriptedMoonlightGateway(),
                identity: nil,
                edges: FakeMoonlightEdges()
            ),
            discovery: WifiConnectionManager.DiscoveryPaths(
                scan: { WifiConnectionManager.ScanResult(broadcast: [], mdns: [], localNetworkDenied: denied.get()) },
                checkDenied: { denied.get() }
            )
        )
        model.windowAppeared()
        model.primeLocalNetwork()
        let becameDenied = await waitUntil { model.wifi.localNetworkDenied && !model.wifi.isDiscoveryActive }
        XCTAssertTrue(becameDenied)

        // Still denied when returning from System Settings -> stays blocked.
        activeSubject.send(())
        try? await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertTrue(model.wifi.localNetworkDenied)
        XCTAssertFalse(model.wifi.isDiscoveryActive)

        // Granted in System Settings -> didBecomeActive recovers and resumes continuous discovery.
        denied.set(false)
        activeSubject.send(())
        let recovered = await waitUntil { !model.wifi.localNetworkDenied && model.wifi.isDiscoveryActive }
        XCTAssertTrue(recovered)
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
