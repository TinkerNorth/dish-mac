// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import XCTest
@testable import DishEngine

/// D-88 engine behaviors: dedicated `editBinding` draft with smart preselection,
/// 100% immediate-apply `controller` page + per-controller Light bar, D-005
/// last-used emulate recall, offline controller memory/forget, and safe TLS-pin
/// preserving address edits.
@MainActor
final class AppModelD88BindingTests: XCTestCase {

    private var defaults: UserDefaults!
    private var suite: String!
    private var store: ConnectionStore!
    private var moonlight: MoonlightConnectionManager!
    private var model: AppContainer!

    private let den = DiscoveredServer(name: "Den", ip: "192.0.2.10", machineId: "den")
    private let host = MoonlightHost(name: "PC", address: "10.0.0.5", uniqueId: "abc")
    private let pad = GameControllerInput.Slot(id: "pad", name: "DualSense", capabilities: .none, battery: nil, family: .dualSense)

    override func setUp() async throws {
        try await super.setUp()
        suite = "dish.test.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suite)
        store = ConnectionStore(defaults: defaults, keyStore: InMemoryKeyStore())
        moonlight = MoonlightConnectionManager(
            store: MoonlightHostStore(defaults: defaults),
            gateway: ScriptedMoonlightGateway(),
            identity: nil,
            edges: FakeMoonlightEdges(),
            discover: { [] }
        )
        model = AppContainer(store: store, defaults: defaults, moonlight: moonlight)
        model.input.slots = [pad]
    }

    override func tearDown() async throws {
        model = nil
        defaults.removePersistentDomain(forName: suite)
        try await super.tearDown()
    }

    private var facts: BindingFacts {
        model.shellFacts.binding
    }

    private func rememberHost() {
        moonlight.store.put(RememberedMoonlightHost(host: host, paired: true))
        moonlight.publishRemembered()
    }

    private func rememberDen() {
        store.remember(den)
        model.wifi.register(WifiConnection(id: den.id, server: den, tickIntervalNs: .max))
    }

    func testSmartPreselectionPicksSingleReadyPcWithoutArmingLeaveGuard() throws {
        rememberHost()
        model.moonlight.mergeDiscovered(host)
        XCTAssertEqual(model.hub.summary(host.id)?.live, .ready)
        model.pageAppeared(.editBinding(slotId: pad.id, preselectedConnectionId: nil))
        let draft = try XCTUnwrap(facts.draft)
        XCTAssertNil(draft.original.connectionId)
        XCTAssertEqual(draft.current.connectionId, host.id)
        XCTAssertFalse(isDirty(draft))
        XCTAssertTrue(canApply(draft))
        model.pageDisappeared(.editBinding(slotId: pad.id, preselectedConnectionId: nil))
    }

    func testControllerPageDoesNotArmBindingDraftAndAppliesLightbarImmediately() {
        model.pageAppeared(.controller(slotId: pad.id))
        XCTAssertNil(facts.draft, "ControllerPage is 100% immediate apply with zero binding draft")
        model.setSlotLightbarMode(.off, slotId: pad.id)
        XCTAssertFalse(model.slotPreferences.preferences(for: pad.id).lightbar)
        XCTAssertFalse(
            effectiveFlags(global: ForwardingFlags(lightbar: true), slot: model.slotPreferences.preferences(for: pad.id)).lightbar
        )
        model.setSlotLightbarMode(.followGame, slotId: pad.id)
        XCTAssertTrue(model.slotPreferences.preferences(for: pad.id).lightbar)
        model.pageDisappeared(.controller(slotId: pad.id))
    }

    func testPreselectedConnectionIdSeedsEditBindingDraftFromPcDetail() throws {
        rememberHost()
        rememberDen()
        model.pageAppeared(.editBinding(slotId: pad.id, preselectedConnectionId: den.id))
        let draft = try XCTUnwrap(facts.draft)
        XCTAssertEqual(draft.current.connectionId, den.id)
        model.pageDisappeared(.editBinding(slotId: pad.id, preselectedConnectionId: den.id))
    }

    func testD005RemembersLastUsedEmulatedTypePerPcAcrossReopenAndSwitch() {
        rememberHost()
        rememberDen()
        model.bind(slotId: pad.id, connectionId: host.id)
        model.setEmulatedType(slotId: pad.id, type: 2)
        XCTAssertEqual(model.lastUsedEmulateTypes[SlotKey(connectionId: host.id, slotId: pad.id)], 2)
        model.unbind(slotId: pad.id)
        model.pageAppeared(.editBinding(slotId: pad.id, preselectedConnectionId: nil))
        model.editBinding(.chooseDestination(den.id))
        model.editBinding(.chooseDestination(host.id))
        XCTAssertEqual(facts.draft?.current.emulatedType, 2)
        model.pageDisappeared(.editBinding(slotId: pad.id, preselectedConnectionId: nil))
    }

    func testImmediateFunctionSwitchWhileDraftOpenIsNotOverwrittenByApplyBinding() throws {
        rememberHost()
        model.bind(slotId: pad.id, connectionId: host.id)
        model.pageAppeared(.editBinding(slotId: pad.id, preselectedConnectionId: nil))
        model.setSlotSwitch(.motion, on: false, slotId: pad.id)
        let draft = try XCTUnwrap(facts.draft)
        XCTAssertFalse(draft.current.motion)
        model.applyBinding(draft)
        XCTAssertFalse(model.slotPreferences.preferences(for: pad.id).motion)
        model.pageDisappeared(.editBinding(slotId: pad.id, preselectedConnectionId: nil))
    }

    func testOfflineRememberedControllerAppearsInOfflineSlotsAndForgetClearsIt() {
        model.slotPreferences.setLightbar(false, for: "pad-offline")
        model.refreshOfflineSlots()
        XCTAssertTrue(model.offlineSlots.contains { $0.id == "pad-offline" && !$0.isConnected })
        model.forgetController(slotId: "pad-offline")
        XCTAssertFalse(model.offlineSlots.contains { $0.id == "pad-offline" })
        XCTAssertTrue(model.slotPreferences.preferences(for: "pad-offline").lightbar)
    }

    func testEditConnectionAddressPreservesExistingTlsPinWhenValidationFails() async {
        rememberDen()
        model.store.setCertPin(host: den.ip, fingerprintHex: "aabbccdd")
        let result = await model.editConnectionAddress(
            connectionId: den.id,
            request: CustomConnectionRequest(proto: .satellite, rawAddress: "   ", rawUdpPort: "")
        )
        XCTAssertEqual(result, EditAddressResult(outcome: .validationFailed(.empty)))
        XCTAssertEqual(model.store.certPin(host: den.ip), "aabbccdd", "TLS pin must stay intact on failed edit")
    }

    func testReadOnlyProbeVerifierRejectsMismatchAndNeverMutatesPinVault() {
        let certA = Data([0x30, 0x82, 0x01, 0x0A, 0xAA])
        let certB = Data([0x30, 0x82, 0x01, 0x0A, 0xBB])
        let pinA = sha256FingerprintHex(certA)
        let pinB = sha256FingerprintHex(certB)
        store.setCertPin(host: den.ip, fingerprintHex: pinA)

        let presentedMismatch = TrackedLock<String?>(nil, "test.probe.pin")
        let mismatched = TrackedLock(false, "test.probe.mismatch")
        let mismatchVerifier = model.wifi.makeReadOnlyProbeVerifier(
            expectedPin: pinA,
            presentedPin: presentedMismatch,
            mismatched: mismatched
        )
        XCTAssertFalse(mismatchVerifier("192.0.2.99", certB))
        XCTAssertTrue(mismatched.withLock { $0 })
        XCTAssertNil(presentedMismatch.withLock { $0 })
        XCTAssertNil(store.certPin(host: "192.0.2.99"), "failed probe must never write a pin")
        XCTAssertEqual(store.certPin(host: den.ip), pinA, "existing pin must stay intact")

        let presentedFirstUse = TrackedLock<String?>(nil, "test.probe.firstUse")
        let firstUseMismatch = TrackedLock(false, "test.probe.firstUseMismatch")
        let readOnlyVerifier = model.wifi.makeReadOnlyProbeVerifier(
            expectedPin: nil,
            presentedPin: presentedFirstUse,
            mismatched: firstUseMismatch
        )
        XCTAssertTrue(readOnlyVerifier("192.0.2.99", certB))
        XCTAssertFalse(firstUseMismatch.withLock { $0 })
        XCTAssertEqual(presentedFirstUse.withLock { $0 }, pinB)
        XCTAssertNil(store.certPin(host: "192.0.2.99"), "read-only probe must not write pinVault before commit")
    }

    func testEditAddressRejectsMismatchedLoopbackSatelliteCertWithoutMutatingPins() async throws {
        let satellite = try FakeSatellite()
        defer { satellite.stop() }
        let ports = try satellite.start()
        try satellite.requireHTTPSTransport()
        rememberDen()
        let wrongPin = String(repeating: "de", count: 32)
        store.setCertPin(host: den.ip, fingerprintHex: wrongPin)

        let result = await model.editConnectionAddress(
            connectionId: den.id,
            request: CustomConnectionRequest(proto: .satellite, rawAddress: "127.0.0.1:\(ports.rest)", rawUdpPort: "\(ports.udp)")
        )
        XCTAssertEqual(result.outcome, .unreachable(host: "127.0.0.1", proto: .satellite, detail: "Security identity changed"))
        XCTAssertNil(result.migratedConnectionId)
        XCTAssertEqual(store.certPin(host: den.ip), wrongPin)
        XCTAssertNil(store.certPin(host: "127.0.0.1"))
    }

    func testEditAddressMigratesLegacyWifiBindingSlotsAndStoresCleanly() async throws {
        let satellite = try FakeSatellite()
        defer { satellite.stop() }
        let ports = try satellite.start()
        try satellite.requireHTTPSTransport()
        let legacy = DiscoveredServer(name: "Den", ip: "192.0.2.10", udpPort: 9876, pairPort: 9877, httpPort: 9877, machineId: "")
        store.remember(legacy)
        store.setSharedKey(String(repeating: "1f", count: 32), for: legacy.id)
        model.wifi.register(WifiConnection(id: legacy.id, server: legacy, tickIntervalNs: .max))
        model.bind(slotId: pad.id, connectionId: legacy.id)
        let oldKey = SlotKey(connectionId: legacy.id, slotId: pad.id)
        model.wifi.typeOverrides.setType(2, for: oldKey)
        model.wifi.motionStatus.setStatus(MotionBackendStatus(sinkSupportedForType: true, backendOk: true), for: oldKey)
        model.wifi.applyAnswers.setAnswer(SlotApplyAnswer(result: "applied", appliedType: 2, backend: "vigem"), for: oldKey)
        model.wifi.markStale(legacy.id)

        let result = await model.editConnectionAddress(
            connectionId: legacy.id,
            request: CustomConnectionRequest(proto: .satellite, rawAddress: "127.0.0.1:\(ports.rest)", rawUdpPort: "\(ports.udp)")
        )
        XCTAssertEqual(result.outcome, .connectedOrUpdated)
        let migratedId = try XCTUnwrap(result.migratedConnectionId)
        XCTAssertNotEqual(migratedId, legacy.id)
        XCTAssertEqual(model.hub.bindings[pad.id], migratedId)
        XCTAssertNotNil(model.wifi.get(migratedId)?.controllerIndex(of: pad.id))
        let newKey = SlotKey(connectionId: migratedId, slotId: pad.id)
        XCTAssertEqual(model.wifi.typeOverrides.typeFor(newKey), 2)
        XCTAssertNotNil(model.wifi.motionStatus.statusFor(newKey))
        XCTAssertNotNil(model.wifi.applyAnswers.state[newKey])
        XCTAssertFalse(model.wifi.staleSatelliteIds.contains(legacy.id))
        XCTAssertNotNil(store.certPin(host: "127.0.0.1"))
        model.wifi.disconnect(id: migratedId)
    }

    func testEditBindingDraftSurvivesPushingControllerSettingsAndReturning() throws {
        rememberHost()
        rememberDen()
        model.pageAppeared(.editBinding(slotId: pad.id, preselectedConnectionId: den.id))
        model.editBinding(.chooseDestination(host.id))
        let edited = try XCTUnwrap(facts.draft)
        XCTAssertEqual(edited.current.connectionId, host.id)
        XCTAssertTrue(isDirty(edited))

        model.pauseEditBindingDiscovery()
        model.pageAppeared(.controller(slotId: pad.id))
        XCTAssertEqual(facts.draft?.current.connectionId, host.id, "pushing Controller settings must not wipe draft")

        model.pageDisappeared(.controller(slotId: pad.id))
        model.pageAppeared(.editBinding(slotId: pad.id, preselectedConnectionId: nil))
        let returned = try XCTUnwrap(facts.draft)
        XCTAssertEqual(returned.current.connectionId, host.id, "returning must keep edits and not re-apply preselection")
        XCTAssertTrue(isDirty(returned))

        model.pageDisappeared(.editBinding(slotId: pad.id, preselectedConnectionId: nil))
        XCTAssertNil(facts.draft)
    }

    func testUnbindingFromControllerSettingsClearsTheEditorsPreviousBinding() throws {
        rememberHost()
        model.bind(slotId: pad.id, connectionId: host.id)
        model.pageAppeared(.editBinding(slotId: pad.id, preselectedConnectionId: nil))
        model.pauseEditBindingDiscovery()
        model.pageAppeared(.controller(slotId: pad.id))
        model.unbind(slotId: pad.id)
        model.pageDisappeared(.controller(slotId: pad.id))
        model.pageAppeared(.editBinding(slotId: pad.id, preselectedConnectionId: nil))
        let draft = try XCTUnwrap(facts.draft)
        XCTAssertNil(draft.original.connectionId)
        XCTAssertNil(draft.current.connectionId)
        XCTAssertNil(facts.candidate?.boundConnectionId)
        XCTAssertFalse(isDirty(draft))
        model.undoUnbindAndBind(slotId: pad.id, connectionId: host.id)
        XCTAssertEqual(facts.draft?.original.connectionId, host.id)
        XCTAssertEqual(facts.draft?.current.connectionId, host.id)
    }
}
