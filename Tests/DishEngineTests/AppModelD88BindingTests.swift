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
    private var model: AppModel!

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
        model = AppModel(store: store, defaults: defaults, moonlight: moonlight)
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
        let outcome = await model.editConnectionAddress(
            connectionId: den.id,
            request: CustomConnectionRequest(proto: .satellite, rawAddress: "   ", rawUdpPort: "")
        )
        XCTAssertEqual(outcome, .validationFailed(.empty))
        XCTAssertEqual(model.store.certPin(host: den.ip), "aabbccdd", "TLS pin must stay intact on failed edit")
    }
}
