// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishEngine
import SwiftUI
import XCTest
@testable import Dish

/// Controller detail (D-70, M-2 immediate controls): renders missing state,
/// immediate switches and family-accurate touchpad picker (Steam 2015 4-pick,
/// Steam 2026 3-pick, DualSense 3-pick), canonical 12-feature F1–F3 matrix,
/// and binding summary with live streaming status.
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
                    PickableType(id: 0, slug: "xbox360", name: "Xbox 360 Controller", shortName: "Xbox", description: ""),
                    PickableType(id: 1, slug: "ds4", name: "DualShock 4", shortName: "DS4", description: ""),
                    PickableType(id: 2, slug: "dualsense", name: "DualSense", shortName: "DualSense", description: "")
                ]
            ),
            family: .dualSense
        )
        pad.preferences.mic = true
        pad.preferences.speaker = true
        return pad
    }

    func testLoadedDualSenseShowsTwelveMatrixRowsAndTouchpadLabel() throws {
        let pad = fullDualSenseFixture()
        let state = controllerPageState(
            ControllerDetailInputs(
                slotId: "pad-1",
                slots: [pad],
                connections: [pad.boundStatus].compactMap(\.self),
                facts: BindingPageFacts(),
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
        XCTAssertEqual(detail.binding.destinationName, "Living Room PC")
        XCTAssertEqual(detail.matrix.count, 12, "F1–F3 matrix has 12 canonical features")
        XCTAssertEqual(detail.matrix.map(\.id), MatrixFeature.allCases)
        let touchpadOptions = try XCTUnwrap(detail.functions.touchpad?.options)
        let padOption = touchpadOptions.first { $0.id == .pad }
        XCTAssertEqual(padOption?.label, "Touchpad", "D-70: Pad renamed to Touchpad")
    }

    func testMicPermissionWarningAppearsInMatrixWhenDenied() {
        var pad = ControllerSlot(
            id: "pad-1",
            name: "DualSense",
            capabilities: ControllerCapabilities(hasMic: true),
            family: .dualSense
        )
        pad.preferences.mic = true

        let rows = featureMatrixRows(slot: pad, global: ForwardingFlags(), micPermitted: false, words: .app)
        let mic = rows.first { $0.id == .microphone }
        XCTAssertEqual(mic?.verdict, L10n.app.microphoneNeedsAccess)
    }

    func testUnbindConfirmationNamesStreamingPc() {
        let dialog = unbindConfirmation(slotId: "pad-1", controllerName: "DualSense", pcName: "Den PC", words: .app)
        XCTAssertEqual(dialog.title, L10n.app.unbindTitle("DualSense"))
        XCTAssertEqual(dialog.message, L10n.app.unbindLiveBody("DualSense", "Den PC"))
        XCTAssertEqual(dialog.confirm, L10n.app.unbindMenu)
    }
}
