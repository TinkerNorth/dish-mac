// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishEngine
import SwiftUI
import XCTest
@testable import Dish

/// Place 1 Home (D-88): pure Bindings ONLY, `B0` empty card, calm `N-1` readiness
/// pill for unbound physical pads, connected + offline standing bindings, and shared strip helpers.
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
        offlineSlots: [ControllerSlot] = [],
        connections: [ConnectionSummary] = [],
        surface: ControllerSurfaceFacts? = nil,
        micPermitted: Bool = true
    ) -> HomePageState {
        homePageState(
            HomeInputs(
                slots: slots,
                offlineSlots: offlineSlots,
                connections: connections,
                surface: surface ?? self.surface(),
                micPermitted: micPermitted
            )
        )
    }

    func testEmptyHomeShowsB0PlaceholderWithoutTrailingAddButtonOrReadyPill() {
        let home = state()
        XCTAssertEqual(home.bindingsSectionTitle, L10n.app.bindingsTitle)
        XCTAssertTrue(home.bindings.isEmpty)
        XCTAssertNil(home.addBindingTitle, "B0 hides trailing + Add a binding")
        XCTAssertNil(home.readyControllersPill)
        XCTAssertEqual(home.emptyBinding.title, L10n.app.noActiveBindings)
        XCTAssertEqual(home.emptyBinding.hint, L10n.app.connectControllerToPcToStart)
        XCTAssertEqual(home.emptyBinding.action, L10n.app.addABinding)
    }

    func testUnboundPhysicalPadsSurfaceCalmReadinessPillAboveBindings() {
        let one = state(slots: [Fix.pad()])
        XCTAssertTrue(one.bindings.isEmpty, "unbound pads live on Controllers, not Bindings")
        XCTAssertEqual(one.readyControllersPill?.text, L10n.app.oneControllerReadyToBind)

        let second = ControllerSlot(id: "pad-2", name: "Xbox Wireless")
        let two = state(slots: [Fix.pad(), second])
        XCTAssertEqual(two.readyControllersPill?.text, L10n.app.nControllersReadyToBind(2))
    }

    func testBoundControllersProduceBindingCardsAndRevealTrailingAddButton() throws {
        var pad = Fix.pad(boundTo: Fix.den)
        let ds = PickableType(id: 2, slug: "dualsense", name: "DualSense", shortName: "DualSense", description: "")
        pad.emulation = SlotEmulation(type: 2, isOverride: false, offered: [ds])
        let unbound = ControllerSlot(id: "pad-2", name: "Switch Pro")
        let home = state(slots: [pad, unbound], connections: [Fix.den])

        XCTAssertEqual(home.addBindingTitle, L10n.app.addABinding)
        XCTAssertEqual(home.readyControllersPill?.text, L10n.app.oneControllerReadyToBind)
        let card = try XCTUnwrap(home.bindings.first)
        XCTAssertEqual(card.visual.routeDetail, "→ Den")
        XCTAssertEqual(card.visual.statusText, L10n.app.streaming)
        XCTAssertEqual(card.visual.emulateValue, "DualSense")
        XCTAssertEqual(card.commandSpec, BindingCardCommandSpec())
    }

    func testOfflineStandingBindingsAppearAsB12WhileUnboundOfflinePadsDoNot() {
        let offlineBound = ControllerSlot(
            id: "off-1",
            name: "DualSense",
            boundConnectionId: Fix.den.id,
            boundStatus: Fix.den,
            isConnected: false
        )
        let offlineUnbound = ControllerSlot(id: "off-2", name: "Xbox", isConnected: false)
        let home = state(offlineSlots: [offlineBound, offlineUnbound], connections: [Fix.den])
        XCTAssertEqual(home.bindings.map(\.id), ["off-1"])
        XCTAssertEqual(home.bindings.first?.visual.statusText, L10n.app.waitingForController)
        XCTAssertNil(home.readyControllersPill, "offline unbound pads are not ready to bind")
    }

    func testStripChipsLeadWithTypeThenToggleableSwitchesIncludingLightbar() throws {
        var pad = Fix.pad(boundTo: Fix.den)
        let xbox = PickableType(id: 0, slug: "xbox360", name: "Xbox 360 Controller", shortName: "Xbox", description: "")
        pad.emulation = SlotEmulation(type: 0, isOverride: false, offered: [xbox])
        let chips = stripChips(pad, global: ForwardingFlags(), micPermitted: true)
        XCTAssertEqual(chips.first?.text, "as Xbox")
        XCTAssertNil(chips.first?.action)
        let rumble = try XCTUnwrap(chips.first { $0.text == "Rumble" })
        XCTAssertEqual(rumble.action, .setSwitch(.rumble, on: false))
        let lightbar = try XCTUnwrap(chips.first { $0.text == "Lightbar" })
        XCTAssertEqual(lightbar.action, .setSwitch(.lightbar, on: false))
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
}
