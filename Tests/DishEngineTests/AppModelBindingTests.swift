// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import XCTest
@testable import DishEngine

/// The Configure binding page through the composition root: opening it
/// seeds a draft from the binding and the switches, an edit changes the
/// draft and nothing else, the one apply writes the binding, the type and
/// the switches together, a Moonlight binding is done at once, a satellite
/// without a session waits for its link and may be cancelled back to what
/// was there, a pad that left fails the apply, and leaving the page drops
/// the draft.
@MainActor
final class AppModelBindingTests: XCTestCase {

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

    private func open() {
        model.pageAppeared(.configureBinding(slotId: pad.id))
    }

    // MARK: - The draft

    func testOpeningThePageSeedsTheDraftFromTheBindingAndTheSwitches() {
        rememberHost()
        model.bind(slotId: pad.id, connectionId: host.id)
        model.setSlotSwitch(.rumble, on: false, slotId: pad.id)
        open()
        let seeded = BindingChoice(connectionId: host.id, emulatedType: nil, rumble: false)
        XCTAssertEqual(facts.draft, BindingDraft(slotId: pad.id, original: seeded))
        XCTAssertEqual(facts.progress, .idle)
    }

    func testTheSeedCarriesTheTypeTheUserPicked() {
        rememberHost()
        model.bind(slotId: pad.id, connectionId: host.id)
        model.setEmulatedType(slotId: pad.id, type: 2)
        open()
        XCTAssertEqual(facts.draft?.original.emulatedType, 2)
    }

    func testAnEditChangesTheDraftAndNothingElse() {
        open()
        model.editBinding(.setRumble(false))
        XCTAssertEqual(facts.draft?.current.rumble, false)
        XCTAssertTrue(model.slotPreferences.preferences(for: pad.id).rumble, "nothing is written before the apply")
    }

    func testTheCandidateFollowsTheDraftsDestination() {
        rememberHost()
        open()
        XCTAssertNil(facts.candidate?.boundConnectionId)
        model.editBinding(.chooseDestination(host.id))
        XCTAssertEqual(facts.candidate?.boundConnectionId, host.id)
        XCTAssertEqual(facts.candidate?.boundStatus?.kind, .moonlight)
        XCTAssertNotNil(facts.candidate?.typeFeatures, "a Moonlight type is known without a catalog")
    }

    func testLeavingThePageDropsTheDraft() {
        open()
        model.editBinding(.setMic(true))
        model.pageDisappeared(.configureBinding(slotId: pad.id))
        XCTAssertNil(facts.draft)
        XCTAssertNil(facts.candidate)
    }

    // MARK: - The one apply

    func testApplyingToAMoonlightHostWritesEverythingAndIsDoneAtOnce() throws {
        rememberHost()
        open()
        model.editBinding(.chooseDestination(host.id))
        model.editBinding(.chooseType(2))
        model.editBinding(.setMotion(false))
        model.editBinding(.setTouchpad(.off))
        let draft = try XCTUnwrap(facts.draft)
        model.applyBinding(draft)
        XCTAssertEqual(facts.progress, .done)
        XCTAssertEqual(model.hub.bindings[pad.id], host.id)
        XCTAssertEqual(model.wifi.typeOverrides.typeFor(SlotKey(connectionId: host.id, slotId: pad.id)), 2)
        let switches = model.slotPreferences.preferences(for: pad.id)
        XCTAssertFalse(switches.motion)
        XCTAssertEqual(switches.touchpad, .off)
        XCTAssertEqual(facts.draft.map(isDirty), false, "what was applied is the new baseline")
    }

    func testAutoClearsAnEarlierPick() throws {
        rememberHost()
        model.bind(slotId: pad.id, connectionId: host.id)
        model.setEmulatedType(slotId: pad.id, type: 2)
        open()
        model.editBinding(.chooseType(nil))
        try model.applyBinding(XCTUnwrap(facts.draft))
        XCTAssertNil(model.wifi.typeOverrides.typeFor(SlotKey(connectionId: host.id, slotId: pad.id)))
    }

    func testASatelliteWithoutASessionWaitsForItsLinkAndCancelPutsEverythingBack() throws {
        rememberDen()
        open()
        model.editBinding(.chooseDestination(den.id))
        model.editBinding(.setRumble(false))
        try model.applyBinding(XCTUnwrap(facts.draft))
        XCTAssertEqual(facts.progress, .running(.binding))
        XCTAssertEqual(model.hub.bindings[pad.id], den.id, "the binding is written before the host is asked")
        XCTAssertNotEqual(model.wifi.connections[den.id]?.state, .idle, "the apply reaches for the host")
        model.cancelApply()
        XCTAssertEqual(facts.progress, .failed(.cancelled))
        XCTAssertNil(model.hub.bindings[pad.id], "the binding the page opened with is back")
        XCTAssertTrue(model.slotPreferences.preferences(for: pad.id).rumble)
        XCTAssertEqual(facts.draft.map(isDirty), true, "the draft is kept for another try")
    }

    func testExplicitUnbindOnlyStopsTheMatchingApply() throws {
        rememberDen()
        open()
        model.editBinding(.chooseDestination(den.id))
        model.editBinding(.chooseType(2))
        try model.applyBinding(XCTUnwrap(facts.draft))
        model.unbind(slotId: "other")
        XCTAssertEqual(facts.progress, .running(.binding))
        model.unbind(slotId: pad.id)
        model.wifi.slotRegistrationFailed.send(pad.id)
        XCTAssertEqual(facts.progress, .idle)
        XCTAssertNil(facts.replaced)
        XCTAssertNil(facts.draft?.current.connectionId)
        XCTAssertNil(model.hub.bindings[pad.id])
        let key = SlotKey(connectionId: den.id, slotId: pad.id)
        XCTAssertNil(model.lastUsedEmulateTypes[key])
        XCTAssertNil(model.wifi.typeOverrides.typeFor(key))
    }

    /// A satellite in session, keyed so the connect goes straight to live.
    private func liveSatellite(_ satellite: FakeSatellite) async throws -> DiscoveredServer {
        let ports = try satellite.start()
        try satellite.requireHTTPSTransport()
        let server = DiscoveredServer(
            name: "Fake",
            ip: "127.0.0.1",
            udpPort: Int(ports.udp),
            pairPort: Int(ports.rest),
            httpPort: Int(ports.rest),
            machineId: satellite.machineId
        )
        let keyHex = String(repeating: "1f", count: 32)
        satellite.pairingKeyHex = keyHex
        store.setSharedKey(keyHex, for: server.id)
        model.connect(server)
        let live = await waitUntil { self.model.hub.summary(server.id)?.live == .connected }
        XCTAssertTrue(live, "the keyed connect reaches live")
        return server
    }

    func testASatelliteInSessionTakesThePutAndItsConfirmationLandsTheRun() async throws {
        let satellite = try FakeSatellite()
        defer { satellite.stop() }
        let server = try await liveSatellite(satellite)
        open()
        model.editBinding(.chooseDestination(server.id))
        try model.applyBinding(XCTUnwrap(facts.draft))
        XCTAssertEqual(facts.progress, .running(.applyingOnHost), "no wait for a link that is up")
        let landed = await waitUntil { self.facts.progress == .done }
        XCTAssertTrue(landed, "the host's confirmation ends the run")
        model.wifi.disconnect(id: server.id)
    }

    private func rejectNewBinding(_ satellite: FakeSatellite) async throws -> DiscoveredServer {
        let server = try await liveSatellite(satellite)
        satellite.controllerApplyFailure = ProtocolConstants.hostDenyBackendUnavailable
        let page = ObservedPage.editBinding(slotId: pad.id, preselectedConnectionId: server.id)
        model.pageAppeared(page)
        model.editBinding(.chooseType(2))
        try model.applyBinding(XCTUnwrap(facts.draft))
        let rejected = await waitUntil { self.facts.progress == .failed(.rejected) }
        XCTAssertTrue(rejected)
        model.dismissApply()
        model.pageDisappeared(page)
        return server
    }

    func testRejectedApplyLeavesNoLiveRouteOrSavedEditAfterTheEditorCloses() async throws {
        let satellite = try FakeSatellite()
        defer { satellite.stop() }
        let server = try await rejectNewBinding(satellite)
        defer { model.disconnect(server.id) }
        XCTAssertNil(facts.draft)
        XCTAssertNil(model.hub.bindings[pad.id])
        XCTAssertNil(model.routing.table.get(pad.id))
        XCTAssertNil(model.hub.rememberedBinding(for: pad.id))
        let key = SlotKey(connectionId: server.id, slotId: pad.id)
        XCTAssertNil(model.lastUsedEmulateTypes[key])
        XCTAssertNil(model.wifi.typeOverrides.typeFor(key))
        let refused = try XCTUnwrap(facts.rejected[pad.id])
        XCTAssertEqual(refused.connectionId, server.id)
        XCTAssertEqual(refused.emulation.type, 2)
        XCTAssertTrue(refused.emulation.isOverride)
    }
}

extension AppModelBindingTests {

    func testRetryUsesTheSubmittedTypeAndCurrentHardwareSettingsAfterDiscardingEdits() async throws {
        let satellite = try FakeSatellite()
        defer { satellite.stop() }
        let server = try await rejectNewBinding(satellite)
        defer { model.disconnect(server.id) }
        let page = ObservedPage.editBinding(slotId: pad.id, preselectedConnectionId: nil)
        model.pageAppeared(page)
        XCTAssertEqual(facts.draft?.current.connectionId, server.id)
        XCTAssertEqual(facts.draft?.current.emulatedType, 2)
        XCTAssertNil(facts.draft?.original.connectionId)
        model.editBinding(.chooseType(1))
        model.setSlotSwitch(.rumble, on: false, slotId: pad.id)
        model.pageDisappeared(page)

        satellite.controllerApplyFailure = nil
        model.retryBinding(slotId: pad.id, connectionId: "other")
        XCTAssertNil(model.hub.bindings[pad.id])
        model.retryBinding(slotId: pad.id, connectionId: server.id)
        let landed = await waitUntil { self.facts.progress == .done }
        XCTAssertTrue(landed)
        XCTAssertNil(facts.rejected[pad.id])
        XCTAssertNil(facts.draft)
        XCTAssertEqual(model.hub.bindings[pad.id], server.id)
        XCTAssertEqual(model.hub.rememberedBinding(for: pad.id)?.emulatedType, 2)
        XCTAssertFalse(model.slotPreferences.preferences(for: pad.id).rumble)
        XCTAssertNotNil(model.routing.table.get(pad.id))
    }

    func testOnlyUnbindingTheFailedPadClearsItsRetry() async throws {
        let satellite = try FakeSatellite()
        defer { satellite.stop() }
        let server = try await rejectNewBinding(satellite)
        defer { model.disconnect(server.id) }
        model.unbind(slotId: "other")
        XCTAssertNotNil(facts.rejected[pad.id])
        model.unbind(slotId: pad.id)
        XCTAssertNil(facts.rejected[pad.id])
        model.retryBinding(slotId: pad.id, connectionId: server.id)
        XCTAssertNil(model.hub.bindings[pad.id])
    }

    func testRetryAsksForPairingWhenThePCNoLongerKnowsTheDevice() async throws {
        let satellite = try FakeSatellite()
        defer { satellite.stop() }
        let server = try await rejectNewBinding(satellite)
        model.wifi.handleTerminalAuth(server.id, loud: false)
        XCTAssertEqual(model.hub.summary(server.id)?.live, .stale)
        model.retryBinding(slotId: pad.id, connectionId: server.id)
        XCTAssertEqual(model.pairingTarget?.id, server.id)
        XCTAssertNil(model.hub.bindings[pad.id])
        model.cancelPairing(server.id)
    }

    func testForgettingTheFailedPCPreventsAnOldRetryFromBindingAgain() async throws {
        let satellite = try FakeSatellite()
        defer { satellite.stop() }
        let server = try await rejectNewBinding(satellite)
        model.forget("other")
        XCTAssertNotNil(facts.rejected[pad.id])
        model.forget(server.id)
        XCTAssertNil(facts.rejected[pad.id])
        model.retryBinding(slotId: pad.id, connectionId: server.id)
        XCTAssertNil(model.hub.bindings[pad.id])
    }

    func testCancelledRetryCannotRestoreARejectedBinding() async throws {
        let satellite = try FakeSatellite()
        defer { satellite.stop() }
        let server = try await rejectNewBinding(satellite)
        defer { model.disconnect(server.id) }
        model.retryBinding(slotId: pad.id, connectionId: server.id)
        model.cancelApply()
        XCTAssertEqual(facts.progress, .failed(.cancelled))
        XCTAssertNil(facts.rejected[pad.id])
        XCTAssertNil(model.hub.bindings[pad.id])
        XCTAssertNil(model.hub.rememberedBinding(for: pad.id))
        XCTAssertNil(model.routing.table.get(pad.id))
    }

    func testRefusingAgainLeavesOneRetryUntilThePadIsRemoved() async throws {
        let satellite = try FakeSatellite()
        defer { satellite.stop() }
        let server = try await rejectNewBinding(satellite)
        defer { model.disconnect(server.id) }
        model.retryBinding(slotId: pad.id, connectionId: server.id)
        let refused = await waitUntil { self.facts.progress == .failed(.rejected) }
        XCTAssertTrue(refused)
        XCTAssertEqual(facts.rejected.count, 1)
        XCTAssertNil(model.hub.bindings[pad.id])
        model.input.slots = []
        XCTAssertTrue(facts.rejected.isEmpty)
        model.input.slots = [pad]
        XCTAssertNil(model.hub.bindings[pad.id])
    }

    func testForgettingThePCStopsAHomeRetryWithoutAnEditorDraft() async throws {
        let satellite = try FakeSatellite()
        defer { satellite.stop() }
        let server = try await rejectNewBinding(satellite)
        model.retryBinding(slotId: pad.id, connectionId: server.id)
        XCTAssertEqual(facts.progress, .running(.applyingOnHost))
        model.forget(server.id)
        model.wifi.slotRegistrationFailed.send(pad.id)
        XCTAssertEqual(facts.progress, .idle)
        XCTAssertNil(facts.replaced)
        XCTAssertTrue(facts.rejected.isEmpty)
        XCTAssertNil(model.hub.bindings[pad.id])
        XCTAssertNil(model.lastUsedEmulateTypes[SlotKey(connectionId: server.id, slotId: pad.id)])
    }

    func testARefusedTypeChangeRetainsOnlyThePreviouslyConfirmedTypeAcrossRestarts() async throws {
        let satellite = try FakeSatellite()
        defer { satellite.stop() }
        let server = try await liveSatellite(satellite)
        defer { model.disconnect(server.id) }
        model.bind(slotId: pad.id, connectionId: server.id)
        model.setEmulatedType(slotId: pad.id, type: 1)
        let ready = await waitUntil { self.model.wifi.get(server.id)?.isSlotApplied(self.pad.id) == true }
        XCTAssertTrue(ready)
        satellite.controllerApplyFailure = ProtocolConstants.hostDenyBackendUnavailable
        open()
        model.editBinding(.chooseType(2))
        try model.applyBinding(XCTUnwrap(facts.draft))
        let rejected = await waitUntil { self.facts.progress == .failed(.rejected) }
        XCTAssertTrue(rejected)
        XCTAssertEqual(facts.rejected[pad.id]?.emulation.type, 2)
        XCTAssertNil(model.hub.bindings[pad.id])
        XCTAssertEqual(model.hub.rememberedBinding(for: pad.id)?.emulatedType, 1)
        XCTAssertEqual(model.currentChoice(pad.id).emulatedType, 1)
        XCTAssertEqual(facts.draft?.current.emulatedType, 2)
        XCTAssertEqual(facts.draft?.original.emulatedType, 1)
    }

    func testReapplyingWhereThePadIsBoundAsksTheHostAgain() async throws {
        let satellite = try FakeSatellite()
        defer { satellite.stop() }
        let server = try await liveSatellite(satellite)
        model.bind(slotId: pad.id, connectionId: server.id)
        let applied = await waitUntil { self.model.wifi.get(server.id)?.isSlotApplied(self.pad.id) == true }
        XCTAssertTrue(applied)
        open()
        try model.applyBinding(XCTUnwrap(facts.draft))
        let landed = await waitUntil { self.facts.progress == .done }
        XCTAssertTrue(landed, "an unchanged binding is sent again for the host to confirm")
        model.wifi.disconnect(id: server.id)
    }

    func testCancellingDuringApplyingOnHostUnbindsNewlyCreatedBindingAndIgnoresLateReply() async throws {
        let satellite = try FakeSatellite()
        defer { satellite.stop() }
        let server = try await liveSatellite(satellite)
        open()
        model.editBinding(.chooseDestination(server.id))
        model.editBinding(.setRumble(false))
        try model.applyBinding(XCTUnwrap(facts.draft))
        XCTAssertEqual(facts.progress, .running(.applyingOnHost))
        XCTAssertEqual(model.hub.bindings[pad.id], server.id)

        model.cancelApply()
        XCTAssertEqual(facts.progress, .failed(.cancelled))
        XCTAssertNil(model.hub.bindings[pad.id], "newly created binding is unbound on cancel")
        XCTAssertNil(model.wifi.get(server.id)?.controllerIndex(of: pad.id))
        XCTAssertTrue(model.slotPreferences.preferences(for: pad.id).rumble, "switches revert to replaced state")
        XCTAssertEqual(facts.draft.map(isDirty), true, "the draft remains editable")

        try? await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertEqual(facts.progress, .failed(.cancelled), "bindingWatch stopped listening")
        model.wifi.disconnect(id: server.id)
    }

    func testCancellingReapplyDuringApplyingOnHostCancelsResendTaskAndRestoresReplacedChoice() async throws {
        let satellite = try FakeSatellite()
        defer { satellite.stop() }
        let server = try await liveSatellite(satellite)
        model.bind(slotId: pad.id, connectionId: server.id)
        model.setEmulatedType(slotId: pad.id, type: 1)
        let applied = await waitUntil { self.model.wifi.get(server.id)?.isSlotApplied(self.pad.id) == true }
        XCTAssertTrue(applied)

        open()
        model.editBinding(.chooseType(2))
        model.editBinding(.setMotion(false))
        try model.applyBinding(XCTUnwrap(facts.draft))
        XCTAssertEqual(facts.progress, .running(.applyingOnHost))
        let resendTask = model.applyResendTask

        model.cancelApply()
        XCTAssertEqual(facts.progress, .failed(.cancelled))
        XCTAssertTrue(resendTask?.isCancelled ?? true)
        XCTAssertNil(model.applyResendTask)
        XCTAssertEqual(model.hub.bindings[pad.id], server.id)
        XCTAssertEqual(model.wifi.typeOverrides.typeFor(SlotKey(connectionId: server.id, slotId: pad.id)), 1)
        XCTAssertTrue(model.slotPreferences.preferences(for: pad.id).motion)

        try? await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertEqual(facts.progress, .failed(.cancelled))
        model.wifi.disconnect(id: server.id)
    }

    func testAPadThatLeftFailsTheApply() throws {
        rememberHost()
        open()
        model.editBinding(.chooseDestination(host.id))
        let draft = try XCTUnwrap(facts.draft)
        model.input.slots = []
        model.applyBinding(draft)
        XCTAssertEqual(facts.progress, .failed(.padGone))
        XCTAssertNil(model.hub.bindings[pad.id])
    }

    func testADraftWithoutADestinationIsNotApplied() throws {
        open()
        try model.applyBinding(XCTUnwrap(facts.draft))
        XCTAssertEqual(facts.progress, .idle)
    }

    func testDismissingAnEndedApplyClearsTheOverlay() throws {
        rememberHost()
        open()
        model.editBinding(.chooseDestination(host.id))
        try model.applyBinding(XCTUnwrap(facts.draft))
        model.dismissApply()
        XCTAssertEqual(facts.progress, .idle)
    }

    func testUnbindingFromThePageReleasesThePadAndReseedsTheDraft() {
        rememberHost()
        model.bind(slotId: pad.id, connectionId: host.id)
        open()
        model.unbindFromDraft()
        XCTAssertNil(model.hub.bindings[pad.id])
        XCTAssertNil(facts.draft?.original.connectionId)
        XCTAssertEqual(facts.draft.map(isDirty), false)
    }

    func testTheGlobalSwitchesReachTheShellFacts() async {
        model.runtime.prefs.settings.motionEnabled = false
        let drawn = await waitUntil { self.model.shellFacts.forwarding.motion == false }
        XCTAssertTrue(drawn, "the pages fold the global switches from the facts")
    }
}
