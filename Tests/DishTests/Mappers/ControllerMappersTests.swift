// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishEngine
import SwiftUI
import XCTest
@testable import Dish

/// Dedicated 100% immediate-apply Controller settings page (`ControllerPage`, D-88):
/// top Binding hand-off card, immediate switches (including per-controller Light bar),
/// hardware capabilities summary, offline `Forget controller`, and twin-slot alias resolution.
final class ControllerMappersTests: XCTestCase {

    func testMissingSlotShowsEmptyState() {
        let state = controllerPageState(
            ControllerDetailInputs(
                slotId: "gone",
                slots: [],
                connections: [],
                facts: BindingPageFacts(),
                micPermitted: true
            ),
            words: .app
        )
        XCTAssertEqual(state, .missing(title: L10n.app.noControllersYet, message: L10n.app.wiredOrBluetooth))
    }

    private func fullDualSenseFixture() -> ControllerSlot {
        var pad = ControllerSlot(
            id: "pad-1",
            name: "DualSense",
            boundConnectionId: "pc-1",
            boundStatus: ConnectionSummary(
                id: "pc-1",
                name: "Living Room PC",
                live: .connected,
                boundSlotId: "pad-1",
                hapticAudioAvailable: true
            ),
            capabilities: ControllerCapabilities(
                hasMotion: true,
                hasTouchpad: true,
                hasRumble: true,
                hasLightbar: true,
                hasTriggerEffects: true,
                hasPlayerLeds: true,
                hasMic: true,
                hasSpeaker: true,
                hasHapticLanes: true,
                hasExtendedButtons: true
            ),
            battery: BatteryReading(level: 80, state: .discharging),
            emulation: SlotEmulation(
                type: 2,
                isOverride: false,
                offered: [
                    PickableType(id: 2, slug: "dualsense", name: "DualSense", shortName: "DualSense", description: "")
                ]
            ),
            family: .dualSense
        )
        pad.preferences.mic = true
        pad.preferences.speaker = true
        pad.preferences.lightbar = false
        return pad
    }

    func testLoadedDualSenseShowsBindingHandOffImmediateLightbarAndCapabilities() throws {
        let pad = fullDualSenseFixture()
        var facts = BindingPageFacts()
        facts.forwarding.lightbar = false
        let state = controllerPageState(
            ControllerDetailInputs(
                slotId: "pad-1",
                slots: [pad],
                connections: [pad.boundStatus].compactMap(\.self),
                facts: facts,
                micPermitted: true
            ),
            words: .app
        )
        guard case let .loaded(detail) = state else {
            return XCTFail("expected loaded controller detail, got \(state)")
        }
        XCTAssertEqual(detail.name, "DualSense")
        XCTAssertTrue(detail.binding.isBound)
        XCTAssertTrue(detail.binding.isStreaming)
        XCTAssertEqual(detail.binding.statusText, L10n.app.streamingDestination("Living Room PC"))
        XCTAssertEqual(detail.binding.actionLabel, L10n.app.openBinding)
        XCTAssertFalse(detail.binding.actionProminent)
        XCTAssertEqual(detail.capabilities.items.count, 7)

        let lightbar = try XCTUnwrap(detail.functions.lightbar)
        XCTAssertEqual(lightbar.selected, .off)
        XCTAssertEqual(lightbar.offInSettingsLabel, L10n.app.offInSettings)
        XCTAssertEqual(lightbar.goToSettingsLabel, L10n.app.goToSettings)

        let touchpadOptions = try XCTUnwrap(detail.functions.touchpad?.options)
        XCTAssertEqual(touchpadOptions.first { $0.id == .pad }?.label, "Touchpad")
        XCTAssertNil(detail.forgetController, "connected controller cannot be forgotten")
    }

    func testOfflineRememberedControllerOffersForgetControllerAndHidesPath() {
        let offline = ControllerSlot(id: "pad-off", name: "DualSense", isConnected: false)
        let state = controllerPageState(
            ControllerDetailInputs(slotId: offline.id, slots: [], offlineSlots: [offline], connections: [], facts: BindingPageFacts())
        )
        guard case let .loaded(detail) = state else {
            return XCTFail("expected offline remembered controller detail")
        }
        XCTAssertFalse(detail.isConnected)
        XCTAssertNil(detail.path)
        XCTAssertEqual(detail.forgetController?.buttonLabel, L10n.app.forgetController)
        XCTAssertEqual(detail.commandSpec, ControllerCardCommandSpec(connected: false, bound: false))
    }

    func testControllerDetailResolvesTwinSlotAliasAndShowsSettingsOffNotice() throws {
        let pad = ControllerSlot(
            id: "hid:057e:2009",
            name: "Switch Pro",
            capabilities: ControllerCapabilities(hasMotion: true, hasRumble: true),
            family: .nintendo
        )
        var facts = BindingPageFacts()
        facts.slotAliases = ["gc:switch-1": "hid:057e:2009"]
        facts.forwarding.motion = false

        let state = controllerPageState(
            ControllerDetailInputs(slotId: "gc:switch-1", slots: [pad], connections: [], facts: facts)
        )
        guard case let .loaded(detail) = state else {
            return XCTFail("expected loaded state across twin alias")
        }
        XCTAssertEqual(detail.id, "hid:057e:2009")
        XCTAssertEqual(detail.binding.statusText, L10n.app.notBound)
        XCTAssertEqual(detail.binding.actionLabel, L10n.app.bind)
        XCTAssertTrue(detail.binding.actionProminent)
        let motionSwitch = try XCTUnwrap(detail.functions.switches.first { $0.key == .motion })
        XCTAssertEqual(motionSwitch.offInSettingsLabel, L10n.app.offInSettings)
        XCTAssertEqual(motionSwitch.goToSettingsLabel, L10n.app.goToSettings)
    }

    func testUnbindConfirmationNamesStreamingPc() {
        let dialog = unbindConfirmation(slotId: "pad-1", controllerName: "DualSense", pcName: "Den PC", words: .app)
        XCTAssertEqual(dialog.title, L10n.app.unbindTitle("DualSense"))
        XCTAssertEqual(dialog.message, L10n.app.unbindLiveBody("DualSense", "Den PC"))
        XCTAssertEqual(dialog.confirm, L10n.app.unbindMenu)
    }

    func testTelemetryLeafHelpersIsolateLinkTextAndStrokeColors() {
        var telemetry = InputTelemetry()
        telemetry.pads["pad-1"] = PadRates(reportHz: 250, motionHz: 100)
        telemetry.reporting = ["pad-1"]
        XCTAssertEqual(controllerCardLinkText(slotId: "pad-1", family: .dualSense, telemetry: telemetry), "DualSense · 250 Hz")
        XCTAssertEqual(controllerCardStrokeColor(slotId: "pad-1", telemetry: telemetry), DishTheme.primary)
        XCTAssertEqual(controllerCardStrokeColor(slotId: "other", telemetry: telemetry), DishTheme.cardStroke)
    }
}
