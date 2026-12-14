// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishEngine
import SwiftUI
import XCTest
@testable import Dish

/// Home (Dish 1.0): 2-column deterministic 340 pt Controller cards (C0–C32)
/// and PC cards (P0–P29), dynamic 16-slot Satellite capacity with "elsewhere"
/// slots, Protocol v5 mouse-control deny reasons, and shared strip helpers.
final class HomeMappersTests: XCTestCase {

    private typealias Fix = MapperFixtures

    private func surface(
        telemetry: InputTelemetry = InputTelemetry(),
        forwarding: ForwardingFlags = ForwardingFlags(),
        inputPaths: [String: SlotInputPath] = [:],
        directOffers: [DirectOffer] = [],
        registering: Bool = false
    ) -> ControllerSurfaceFacts {
        ControllerSurfaceFacts(
            telemetry: telemetry,
            forwarding: forwarding,
            inputPaths: inputPaths,
            directOffers: directOffers,
            controllerRegistering: registering
        )
    }

    private func state(
        slots: [ControllerSlot] = [],
        connections: [ConnectionSummary] = [],
        surface: ControllerSurfaceFacts? = nil,
        micPermitted: Bool = true
    ) -> HomePageState {
        homePageState(
            HomeInputs(
                slots: slots,
                connections: connections,
                surface: surface ?? self.surface(),
                micPermitted: micPermitted
            )
        )
    }

    func testHomeWithNoControllersOrPcsShowsEmptyPlaceholders() {
        let home = state()
        XCTAssertTrue(home.controllers.isEmpty)
        XCTAssertTrue(home.pcs.isEmpty)
        XCTAssertEqual(home.emptyController.title, L10n.app.noControllersYet)
        XCTAssertEqual(home.emptyPc.title, L10n.app.noPcsYet)
    }

    func testUnboundControllerCardOffersBindAndUnboundCommandSpec() throws {
        let home = state(slots: [Fix.pad()])
        let card = try XCTUnwrap(home.controllers.first)
        XCTAssertEqual(card.name, "DualSense")
        XCTAssertEqual(card.visual.statusText, L10n.app.notBound)
        XCTAssertEqual(card.visual.keyAction?.title, L10n.app.bind)
        XCTAssertEqual(card.commandSpec, ControllerCardCommandSpec(bound: false, keyAction: .bind))
    }

    func testBoundControllerCardShowsStreamingDestinationAndEmulation() throws {
        var pad = Fix.pad(boundTo: Fix.den)
        let ds = PickableType(id: 2, slug: "dualsense", name: "DualSense", shortName: "DualSense", description: "")
        pad.emulation = SlotEmulation(type: 2, isOverride: false, offered: [ds])
        let home = state(slots: [pad], connections: [Fix.den])
        let card = try XCTUnwrap(home.controllers.first)
        XCTAssertEqual(card.visual.statusText, L10n.app.streaming)
        XCTAssertEqual(card.visual.sendsToValue, "Den")
        XCTAssertEqual(card.visual.emulateValue, "DualSense")
        XCTAssertEqual(card.commandSpec, ControllerCardCommandSpec(bound: true))
    }

    func testMicPermissionWarningAppearsOnControllerCard() throws {
        var pad = Fix.pad(boundTo: Fix.den)
        pad.preferences.mic = true
        let home = state(slots: [pad], connections: [Fix.den], micPermitted: false)
        let card = try XCTUnwrap(home.controllers.first)
        XCTAssertEqual(card.visual.statusText, L10n.app.microphoneNeedsAccess)
        XCTAssertEqual(card.commandSpec, ControllerCardCommandSpec(bound: true, fix: .allow))
    }

    func testPcCardShowsDynamicSixteenSlotsAndElsewhereBreakdown() throws {
        let pc = ConnectionSummary(
            id: "den",
            name: "Den",
            address: "192.0.2.10",
            live: .connected,
            boundSlotId: "pad",
            latencyMs: 2.0,
            compat: .current,
            kind: .satellite,
            boundSlotIds: ["pad"],
            maxControllers: 16,
            otherSlots: 2
        )
        let home = state(slots: [Fix.pad(boundTo: pc)], connections: [pc])
        let card = try XCTUnwrap(home.pcs.first)
        XCTAssertEqual(card.name, "Den")
        XCTAssertEqual(card.visual.slotsValue, L10n.app.nOfNNYoursNElsewhere(3, 16, 1, 2))
        XCTAssertEqual(card.commandSpec, PcCardCommandSpec(primary: nil, canDisconnect: true, isPaired: true))
    }

    func testPcCardDistinguishesDisabledByHostFromNotSupported() {
        let off = ConnectionSummary(
            id: "a",
            name: "Windows PC",
            live: .connected,
            boundSlotId: nil,
            mouseControlDenyReason: ProtocolConstants.hostDenyDisabledByHost
        )
        let unsupported = ConnectionSummary(
            id: "b",
            name: "Linux PC",
            live: .connected,
            boundSlotId: nil,
            mouseControlDenyReason: ProtocolConstants.hostDenyNotSupported
        )
        let home = state(connections: [off, unsupported])
        XCTAssertEqual(home.pcs[0].visual.sessionValue, L10n.app.mouseControlIsOff)
        XCTAssertEqual(home.pcs[1].visual.sessionValue, L10n.app.mouseControlNotSupported)
    }

    func testStripChipsLeadWithTypeThenToggleableSwitches() throws {
        var pad = Fix.pad(boundTo: Fix.den)
        let xbox = PickableType(id: 0, slug: "xbox360", name: "Xbox 360 Controller", shortName: "Xbox", description: "")
        pad.emulation = SlotEmulation(type: 0, isOverride: false, offered: [xbox])
        let chips = stripChips(pad, global: ForwardingFlags(), micPermitted: true)
        XCTAssertEqual(chips.first?.text, "as Xbox")
        XCTAssertNil(chips.first?.action)
        let rumble = try XCTUnwrap(chips.first { $0.text == "Rumble" })
        XCTAssertEqual(rumble.action, .setSwitch(.rumble, on: false))
        let lightbar = try XCTUnwrap(chips.first { $0.text == "Lightbar" })
        XCTAssertNil(lightbar.action)
    }

    func testMicChipMutesAndLampIsAFact() throws {
        var pad = Fix.pad(boundTo: Fix.den)
        pad.audio = ControllerAudioState(plan: Fix.armedPlan(), micLed: .on)
        let chips = stripChips(pad, global: ForwardingFlags(), micPermitted: true)
        XCTAssertEqual(try XCTUnwrap(chips.first { $0.text == "Mic live" }).action, .setMicMuted(true))
        XCTAssertNil(try XCTUnwrap(chips.first { $0.text == "Mic lamp" }).action)
    }

    func testBatteryWordAndPadNodeDetail() {
        XCTAssertEqual(batteryChipText(BatteryReading(level: 100, state: .full)), "Battery full")
        XCTAssertEqual(batteryChipText(BatteryReading(level: 40, state: .charging)), "Battery 40% ↑")
        XCTAssertEqual(batteryChipText(BatteryReading(level: nil, state: .charging)), "Battery charging")
        XCTAssertEqual(batteryChipText(BatteryReading(level: 12, state: .unknown)), "Battery 12%")
        XCTAssertEqual(batteryChipText(BatteryReading(level: nil, state: .discharging)), "Battery level unknown")
        var pad = Fix.pad(boundTo: Fix.den)
        pad.battery = BatteryReading(level: 80, state: .discharging)
        XCTAssertEqual(padNodeDetail(pad), "DualSense · Battery 80%")
    }

    func testFooterCarriesRatesAndTotal() {
        let s = surface(telemetry: InputTelemetry(eventsPerSecond: 250, sendsPerSecond: 248, totalSent: 9001))
        XCTAssertEqual(state(surface: s).footer, TelemetryFooterState(rates: "events/s 250   sends/s 248", total: "total 9,001"))
    }

    // MARK: - D-83 Live Home surfacing, loaders, and distinct CTAs

    func testHomeHeadersAndEmptyCardUseDistinctD83CtaGrammar() {
        let empty = state()
        XCTAssertNil(empty.manageConnectionsTitle, "D-84.3: hide Manage connections when pcs are empty")
        XCTAssertEqual(empty.emptyPc.action, "Add a connection")
        XCTAssertEqual(empty.customConnectionTitle, "Custom connection")

        let populated = state(connections: [Fix.den])
        XCTAssertEqual(populated.manageConnectionsTitle, "Manage connections")
    }

    func testUnprimedEmptyHomeShowsContinuePrimerWithoutScanningLoader() {
        var facts = ConnectionsFacts()
        facts.localNetworkPrimed = false
        facts.discoveryActive = true
        let home = homePageState(HomeInputs(connectionsFacts: facts))
        guard case let .priming(card) = home.emptyPcBanner else {
            return XCTFail("expected inline Local Network primer before cold OS prompt")
        }
        XCTAssertEqual(card.action, "Continue")
        XCTAssertEqual(card.customAction, "Custom connection")
    }

    func testDeniedEmptyHomeShowsSettingsRecoveryWithoutScanningLoader() {
        var facts = ConnectionsFacts()
        facts.localNetworkPrimed = true
        facts.localNetworkDenied = true
        facts.discoveryActive = true
        let home = homePageState(HomeInputs(connectionsFacts: facts))
        guard case let .denied(_, message, settings) = home.emptyPcBanner else {
            return XCTFail("expected calm System Settings recovery on denial")
        }
        XCTAssertEqual(message, L10n.app.localNetworkDenied)
        XCTAssertEqual(settings.title, "Open System Settings")
    }

    func testPrimedEmptyHomeShowsIndeterminateLoaderWhileForegroundDiscoveryRuns() {
        var facts = ConnectionsFacts()
        facts.localNetworkPrimed = true
        facts.discoveryActive = true
        let home = homePageState(HomeInputs(connectionsFacts: facts))
        XCTAssertEqual(home.emptyPcBanner, .scanning("Looking for PCs on your network…"))
    }

    func testHomeSurfacesDiscoveredUnpairedSatellitesAndMoonlightHostsBelowPairedPcs() {
        let pairedSat = Fix.den
        let foundSat = ConnectionSummary(
            id: "mid:sat-found",
            name: "Living Room",
            address: "10.0.0.12",
            live: .found,
            boundSlotId: nil,
            kind: .satellite
        )
        let foundMoon = ConnectionSummary(
            id: "moonlight:10.0.0.15",
            name: "Apollo Box",
            address: "10.0.0.15",
            live: .found,
            boundSlotId: nil,
            kind: .moonlight
        )
        var facts = ConnectionsFacts()
        facts.localNetworkPrimed = true
        facts.discoveryActive = true
        let home = homePageState(HomeInputs(
            connections: [pairedSat],
            discovered: [foundSat, foundMoon],
            connectionsFacts: facts
        ))
        XCTAssertEqual(home.emptyPcBanner, .none, "settled Home with 1+ PCs keeps no jumping loader")
        XCTAssertEqual(home.pcs.map(\.id), [pairedSat.id, foundSat.id, foundMoon.id])
        XCTAssertEqual(home.pcs[1].visual.statusText, L10n.app.found)
        XCTAssertEqual(home.pcs[1].visual.action?.title, L10n.app.pair)
        XCTAssertEqual(home.pcs[1].commandSpec.primary, .pair)
        XCTAssertEqual(home.pcs[2].visual.statusText, L10n.app.found)
        XCTAssertEqual(home.pcs[2].visual.action?.title, L10n.app.pair)
        XCTAssertEqual(home.pcs[2].commandSpec.primary, .pair)
    }

    func testHomeShowsCancelOnMoonlightHostWhilePairingInFlight() throws {
        let moon = ConnectionSummary(
            id: "moonlight:10.0.0.15",
            name: "Apollo Box",
            address: "10.0.0.15",
            live: .stale,
            boundSlotId: nil,
            kind: .moonlight
        )
        var facts = ConnectionsFacts()
        facts.moonlight.pairingInFlight = [moon.id]
        let home = homePageState(HomeInputs(connections: [moon], connectionsFacts: facts))
        let card = try XCTUnwrap(home.pcs.first)
        XCTAssertEqual(card.visual.statusText, L10n.app.pairingEllipsis)
        XCTAssertEqual(card.visual.action?.title, L10n.app.cancel)
        XCTAssertEqual(card.commandSpec.primary, .cancel)
    }
}
