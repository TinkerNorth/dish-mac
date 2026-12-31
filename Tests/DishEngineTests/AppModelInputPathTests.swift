// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Combine
import DishCore
import XCTest
@testable import DishEngine

/// The input paths through the composition root: a Direct pad joins the
/// slot list the UI reads, its path facts reach the shell, a pick the model
/// cannot take is refused and stores nothing, a check's verdict lands in
/// the facts and the flight recorder, and Diagnostics reads the path and
/// the raw rate on its own tick.
@MainActor
final class AppModelInputPathTests: XCTestCase {

    private static let n64 = "hid:057e:2019"

    private var defaults: UserDefaults!
    private var reader: FakeHidPadReader!
    private var model: AppContainer!

    override func setUp() async throws {
        try await super.setUp()
        defaults = makeDefaults()
        reader = FakeHidPadReader()
        model = AppContainer(
            store: ConnectionStore(defaults: defaults, keyStore: InMemoryKeyStore()),
            defaults: defaults,
            hardware: .only { $0.hidPads = reader },
            moonlight: MoonlightConnectionManager(
                store: MoonlightHostStore(defaults: defaults),
                gateway: ScriptedMoonlightGateway(),
                identity: nil,
                edges: FakeMoonlightEdges()
            ),
            discovery: WifiConnectionManager.DiscoveryPaths { WifiConnectionManager.ScanResult(broadcast: [], mdns: []) }
        )
    }

    override func tearDown() async throws {
        model = nil
        try await super.tearDown()
    }

    private func arriveN64() throws -> HidPadLane {
        let wiring = try XCTUnwrap(reader.wiring, "the root starts the reader")
        let candidate = try DirectFixtures.candidate(DirectFixtures.nintendoProperties(productId: 0x2019))
        let lane = DirectFixtures.lane(candidate, slotId: Self.n64, wiring: wiring)
        model.input.paths.hidPadArrived(HidPadArrival(slotId: Self.n64, lane: lane, probe: GameControllerProbe { true }))
        return lane
    }

    func testADirectPadJoinsTheSlotListWithItsPathAndPlayerNumber() throws {
        _ = try arriveN64() // The lane is not under test here.
        let slot = try XCTUnwrap(model.slots.first { $0.id == Self.n64 })
        XCTAssertEqual(slot.name, "Nintendo N64 Online Controller")
        XCTAssertEqual(slot.family, .nintendo)
        let path = try XCTUnwrap(model.shellFacts.inputPaths[Self.n64])
        XCTAssertEqual(path.source, .direct)
        XCTAssertEqual(path.reason, .directByModel)
        XCTAssertEqual(path.playerNumber, 1)
        XCTAssertTrue(model.diagnosticsLog.state.contains { $0.kind == .padPathChosen && $0.path == .chosen(.direct, .directByModel) })
    }

    func testAPickTheModelCannotTakeIsRefusedAndStoresNothing() throws {
        _ = try arriveN64() // The lane is not under test here.
        XCTAssertFalse(model.pickInputPath(slotId: Self.n64, .standard))
        XCTAssertNil(defaults.dictionary(forKey: "usb_path_choices"))
        XCTAssertEqual(model.shellFacts.inputPaths[Self.n64]?.source, .direct)
    }

    func testTheCheckYieldsItsVerdictInTheFactsAndTheFlightRecorder() throws {
        let lane = try arriveN64()
        model.startInputCheck(slotId: Self.n64)
        guard case .running = model.shellFacts.inputPaths[Self.n64]?.check else { return XCTFail("the check runs") }
        feedReport(DirectFixtures.n64Idle, to: lane)
        feedReport(DirectFixtures.n64PressedA, to: lane)
        spinMainUntil { model.shellFacts.inputPaths[Self.n64]?.check == .concluded(.dishReadsIt, offer: CheckOffer.none) }
        XCTAssertEqual(model.shellFacts.inputPaths[Self.n64]?.check, .concluded(.dishReadsIt, offer: CheckOffer.none))
        XCTAssertTrue(model.diagnosticsLog.state.contains { $0.kind == .padCheckConcluded && $0.path == .verdict(.dishReadsIt) })
    }

    func testDiagnosticsReadsThePathTheUsbIdAndTheRawRateOnItsTick() throws {
        let lane = try arriveN64()
        model.pageAppeared(.diagnostics)
        for _ in 0 ..< 40 {
            feedReport(DirectFixtures.n64Idle, to: lane)
        }
        model.runtime.diagnostics.refresh()
        let pad = try XCTUnwrap(model.runtime.diagnostics.state.pads.first { $0.id == Self.n64 })
        XCTAssertEqual(pad.inputPath?.source, .direct)
        XCTAssertEqual(pad.hardwareId, HidHardwareId(vendorId: 0x057E, productId: 0x2019), "a Direct pad names its own USB ID")
        XCTAssertNotNil(pad.inputPath?.rawReportHz, "sampled on the Diagnostics tick")
        model.pageDisappeared(.diagnostics)
    }

    func testAPadThatKeepsDroppingReachesTheAppOncePerBurstByName() throws {
        var names: [String] = []
        let subscription = model.padKeepsDisconnecting.sink { names.append($0) }
        for _ in 0 ..< 4 {
            _ = try arriveN64() // The lane is not under test here.
            model.input.paths.hidPadRemoved(slotId: Self.n64)
        }
        XCTAssertEqual(names, ["Nintendo N64 Online Controller"], "the fourth drop is the same burst")
        subscription.cancel()
    }

    func testTheControllerSupportPagesOpenTheirWorkAsTheyShowAndEndItAsTheyGo() throws {
        _ = try arriveN64() // The lane is not under test here.
        model.pageAppeared(.checkButtons(slotId: Self.n64))
        XCTAssertEqual(model.shellFacts.buttonCheck?.phase, .notRemappable, "the N64 is read by its fixed decoder")
        model.skipButtonCheckStep()
        model.resetButtonCheck()
        model.restartButtonCheck()
        XCTAssertEqual(model.shellFacts.buttonCheck?.phase, .notRemappable, "a pad with no walk ignores the walk's intents")
        model.pageDisappeared(.checkButtons(slotId: Self.n64))
        XCTAssertNil(model.shellFacts.buttonCheck)
        model.pageAppeared(.helpSupport(deviceKey: "057e:2019"))
        XCTAssertEqual(model.shellFacts.supportCapture?.known, true)
        model.nextSupportStep()
        model.skipSupportStep()
        XCTAssertEqual(model.shellFacts.supportCapture?.capture.records, [], "no device found, no step taken")
        model.pageDisappeared(.helpSupport(deviceKey: "057e:2019"))
        XCTAssertNil(model.shellFacts.supportCapture)
    }

    // MARK: - A Steam Controller's trackpads

    private static let steam = "hid:28de:1102"

    /// A Steam Controller is offered once GameController's settle has said
    /// no, on the live scheduler's clock, and read only on the user's pick.
    private func arriveSteamController() throws -> HidPadLane {
        let wiring = try XCTUnwrap(reader.wiring, "the root starts the reader")
        let candidate = try DirectFixtures.candidate(DirectFixtures.valveProperties(productId: 0x1102, interfaceNumber: 2))
        let lane = DirectFixtures.lane(candidate, slotId: Self.steam, wiring: wiring)
        model.input.paths.hidPadArrived(HidPadArrival(slotId: Self.steam, lane: lane, probe: GameControllerProbe { false }))
        XCTAssertTrue(settled { !self.model.input.paths.offers.state.isEmpty }, "the pad is offered")
        XCTAssertTrue(model.pickInputPath(slotId: Self.steam, .direct))
        return lane
    }

    private func settled(_ predicate: () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(2)
        while !predicate(), Date() < deadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.02))
        }
        return predicate()
    }

    func testASteamControllersSlotShowsThePickInForceAndItsLaneRoutesByIt() throws {
        let lane = try arriveSteamController()
        let slot = try XCTUnwrap(model.slots.first { $0.id == Self.steam })
        XCTAssertEqual(slot.trackpads, .rightStickByDefault)
        XCTAssertEqual(slot.preferences.touchpad, .stick, "the 2015 pad's default, nothing chosen")
        XCTAssertEqual(lane.trackpadPick, .stick)
        model.setTouchpadPick(.pad, slotId: Self.steam)
        XCTAssertEqual(model.slots.first { $0.id == Self.steam }?.preferences.touchpad, .pad)
        XCTAssertEqual(lane.trackpadPick, .pad, "the lane hears the pick without a report in between")
    }

    // MARK: - D-82 Twin-slot swap & grid-fact rate isolation

    func testTwinSlotMigrationPreservesBindingOverridesPreferencesDeadzonesMutesAndDraft() {
        let host = MoonlightHost(name: "PC", address: "10.0.0.5", uniqueId: "pc-1")
        model.moonlight.store.put(RememberedMoonlightHost(host: host, paired: true))
        model.moonlight.publishRemembered()

        let gcId = "gc:switch-pro:1"
        let directId = "hid:057e:2009"
        let gcSlot = GameControllerInput.Slot(
            id: gcId,
            name: "Pro Controller",
            capabilities: ControllerCapabilities(hasMotion: true),
            family: .nintendo
        )
        let directSlot = GameControllerInput.Slot(
            id: directId,
            name: "Pro Controller",
            capabilities: ControllerCapabilities(hasMotion: true, hasRumble: true),
            family: .nintendo
        )
        model.input.slots = [gcSlot]
        model.bind(slotId: gcId, connectionId: host.id)
        XCTAssertEqual(model.hub.bindings[gcId], host.id)
        model.setEmulatedType(slotId: gcId, type: 2)
        model.setSlotSwitch(.motion, on: false, slotId: gcId)
        model.setStickDeadzone(percent: 14, slotId: gcId)
        model.setMicMuted(true, slotId: gcId)
        model.pageAppeared(.editBinding(slotId: gcId, preselectedConnectionId: nil))

        let identity = LogicalPadIdentity(vendorId: 0x057E, productId: 0x2009, unitKey: "0")
        model.input.performSlotBatch {
            model.input.mutateSlots { $0 = [directSlot] }
            model.handleTwinSlotMigrated(from: gcId, to: directId, identity: identity)
        }
        // Drain one main run-loop turn so any Combine `afterMutationSettles()` observers
        // (AudioPipeline claims, binding memory) also verify the migrated slot ID.
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))

        XCTAssertNil(model.hub.bindings[gcId])
        XCTAssertEqual(model.hub.bindings[directId], host.id)
        XCTAssertEqual(model.wifi.typeOverrides.typeFor(SlotKey(connectionId: host.id, slotId: directId)), 2)
        XCTAssertFalse(model.slotPreferences.preferences(for: directId).motion)
        XCTAssertEqual(model.deadzonePreferences.zones(for: directId).stickPercent, 14)
        XCTAssertTrue(model.audio.mutes.isMuted(directId))
        XCTAssertEqual(model.bindingPageFacts.binding.draft?.slotId, directId)
        XCTAssertEqual(model.resolveCurrentSlotId(gcId), directId)
        XCTAssertEqual(model.bindingPageFacts.lastUsedEmulateTypes[SlotKey(connectionId: host.id, slotId: directId)], 2)
        model.pageDisappeared(.editBinding(slotId: directId, preselectedConnectionId: nil))
    }

    func testGridFactsStripRawReportHzJitterToPreventGridRebuilds() throws {
        let lane = try arriveN64()
        model.input.paths.publishFacts()
        let before = model.inputPathGridFacts[Self.n64]
        XCTAssertNotNil(before)
        XCTAssertNil(before?.rawReportHz)
        for _ in 0 ..< 25 {
            feedReport(DirectFixtures.n64Idle, to: lane)
        }
        model.input.paths.sampleRawRatesNow()
        XCTAssertEqual(model.inputPathGridFacts[Self.n64], before)
    }
}
