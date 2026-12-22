// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishEngine
import SwiftUI
import XCTest
@testable import Dish

/// Verifies dedicated `EditBindingPage` mapper (D-88): strictly Draft + Apply,
/// `What reaches your game` 12-feature matrix with inline `Switch to Direct` and `Allow`
/// quick-fixes, D-005 `"Last used on <PC>"` badge, preselected PC, and twin-slot alias resolution.
final class EditBindingMappersTests: XCTestCase {

    private func dualSense(boundTo pc: ConnectionSummary?) -> ControllerSlot {
        let types = [
            PickableType(id: 0, slug: "xbox360", name: "Xbox 360 Controller", shortName: "Xbox", description: ""),
            PickableType(id: 1, slug: "ds4", name: "DualShock 4", shortName: "DS4", description: ""),
            PickableType(id: 2, slug: "dualsense", name: "DualSense", shortName: "DualSense", description: "")
        ]
        var pad = ControllerSlot(
            id: "pad-1",
            name: "DualSense",
            boundConnectionId: pc?.id,
            boundStatus: pc,
            capabilities: ControllerCapabilities(
                hasMotion: true,
                hasTouchpad: true,
                hasRumble: true,
                hasLightbar: true,
                hasTriggerEffects: true,
                hasPlayerLeds: false,
                hasMic: true,
                hasSpeaker: true
            ),
            emulation: SlotEmulation(type: 2, isOverride: false, offered: types),
            family: .dualSense
        )
        pad.preferences.mic = true
        return pad
    }

    func testMissingSlotProducesMissingState() {
        let state = editBindingPageState(
            EditBindingInputs(slotId: "gone", slots: [], connections: [], facts: BindingPageFacts())
        )
        XCTAssertEqual(state, .missing(title: L10n.app.noControllersYet, message: L10n.app.wiredOrBluetooth))
    }

    func testEditBindingSurfacesWhatReachesYourGameWithInlineDirectAndMicQuickFixes() throws {
        let pc = ConnectionSummary(id: "pc-1", name: "Den PC", live: .connected, boundSlotId: "pad-1", boundSlotIds: ["pad-1"])
        let pad = dualSense(boundTo: pc)
        var facts = BindingPageFacts()
        var standardPath = SlotInputPath(source: .standard, reason: .macOSReads)
        standardPath.picks = [.standard, .direct]
        facts.inputPaths[pad.id] = standardPath

        let state = editBindingPageState(
            EditBindingInputs(
                slotId: pad.id,
                slots: [pad],
                connections: [pc],
                facts: facts,
                micPermitted: false
            )
        )
        guard case let .loaded(detail) = state else {
            return XCTFail("expected loaded EditBinding state")
        }
        XCTAssertEqual(detail.matrixTitle, L10n.app.whatReachesYourGame)
        XCTAssertEqual(detail.matrix.count, 12)
        XCTAssertEqual(detail.controllerSettingsLabel, L10n.app.controllerSettings)
        let micRow = try XCTUnwrap(detail.matrix.first { $0.id == .microphone })
        XCTAssertEqual(micRow.quickFix, .allowMicrophone)
        XCTAssertEqual(micRow.quickFixLabel, L10n.app.allowMenu)
        let ledRow = try XCTUnwrap(detail.matrix.first { $0.id == .playerLeds })
        XCTAssertEqual(ledRow.quickFix, .switchToDirect)
        XCTAssertEqual(ledRow.quickFixLabel, L10n.app.switchToDirect)
    }

    func testEditBindingResolvesTwinAliasPreselectsConnectionAndShowsLastUsedBadge() throws {
        let pc = ConnectionSummary(id: "pc-1", name: "Living Room PC", live: .ready, boundSlotId: nil)
        let types = [
            PickableType(id: 0, slug: "xbox360", name: "Xbox 360 Controller", shortName: "Xbox", description: ""),
            PickableType(id: 1, slug: "ds4", name: "DualShock 4", shortName: "DS4", description: "")
        ]
        let pad = ControllerSlot(
            id: "hid:057e:2009",
            name: "Switch Pro",
            emulation: SlotEmulation(type: 1, isOverride: true, offered: types),
            family: .nintendo
        )
        var facts = BindingPageFacts()
        facts.slotAliases = ["gc:switch-1": "hid:057e:2009"]
        facts.lastUsedEmulateTypes = [SlotKey(connectionId: pc.id, slotId: pad.id): 1]

        let state = editBindingPageState(
            EditBindingInputs(
                slotId: "gc:switch-1",
                preselectedConnectionId: pc.id,
                slots: [pad],
                connections: [pc],
                facts: facts
            )
        )
        guard case let .loaded(detail) = state else {
            return XCTFail("expected loaded EditBinding state across twin alias")
        }
        XCTAssertEqual(detail.id, "hid:057e:2009")
        XCTAssertEqual(detail.draft.current.connectionId, pc.id)
        XCTAssertEqual(detail.bar.apply, L10n.app.bind)
        let ds4 = try XCTUnwrap(detail.emulate?.options.first { $0.id == 1 })
        XCTAssertEqual(ds4.badge, L10n.app.lastUsedOn("Living Room PC"))
    }

    func testEditBindingStackRetentionPreselectionConsumptionAndDetailCommands() {
        XCTAssertEqual(activePreselectedConnectionId("pc-1", consumed: false), "pc-1")
        XCTAssertNil(activePreselectedConnectionId("pc-1", consumed: true))

        let pushedController: [Page] = [
            .editBinding(slotId: "gc:pad-1", preselectedConnectionId: "pc-1"),
            .controller(slotId: "gc:pad-1")
        ]
        XCTAssertTrue(isEditBindingStillOnStack(path: pushedController, slotId: "gc:pad-1", aliases: [:]))
        XCTAssertTrue(isEditBindingStillOnStack(path: pushedController, slotId: "hid:pad-1", aliases: ["gc:pad-1": "hid:pad-1"]))
        XCTAssertFalse(isEditBindingStillOnStack(path: [.controller(slotId: "gc:pad-1")], slotId: "gc:pad-1", aliases: [:]))

        let unboundGroups = editBindingDetailCommandGroups(
            BindingCardCommandSpec(fix: .seeAll, primary: .bindElsewhere),
            isBound: false
        )
        XCTAssertEqual(unboundGroups, [], "unbound detail menu excludes card-only commands and Unbind")

        let boundDirectGroups = editBindingDetailCommandGroups(
            BindingCardCommandSpec(fix: .switchToDirect, primary: .tryAgain),
            isBound: true
        )
        XCTAssertEqual(boundDirectGroups.flatMap(\.items).map(\.kind), [.switchToDirect, .unbind])
    }
}
