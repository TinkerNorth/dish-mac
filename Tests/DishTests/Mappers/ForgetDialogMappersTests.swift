// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishEngine
import XCTest
@testable import Dish

/// Forget confirmation tests extracted so `ConnectionsMappersTests` stays under type length limits.
final class ForgetDialogMappersTests: XCTestCase {

    private func satellite(_ live: LinkState, bound: [String] = []) -> ConnectionSummary {
        ConnectionSummary(
            id: "mid:den",
            name: "Den",
            address: "10.0.0.2",
            udpPort: 9876,
            live: live,
            boundSlotId: bound.first,
            boundSlotIds: bound
        )
    }

    private func host(bound: [String] = []) -> ConnectionSummary {
        ConnectionSummary(
            id: "moonlight:10.0.0.9",
            name: "PC",
            address: "10.0.0.9",
            live: .ready,
            boundSlotId: bound.first,
            kind: .moonlight,
            boundSlotIds: bound
        )
    }

    private func pad(_ id: String, _ name: String) -> ControllerSlot {
        ControllerSlot(id: id, name: name)
    }

    func testNothingWaitingHidesTheDialog() {
        XCTAssertFalse(forgetDialog(nil, connections: [satellite(.saved)], slots: []).shown)
        XCTAssertFalse(forgetDialog("gone", connections: [satellite(.saved)], slots: []).shown, "the row left meanwhile")
    }

    func testForgettingASatelliteSaysItsKeyGoes() {
        let dialog = forgetDialog("mid:den", connections: [satellite(.saved)], slots: [])
        XCTAssertTrue(dialog.shown)
        XCTAssertEqual(dialog.title, "Forget Den?")
        XCTAssertEqual(dialog.message, "Its pairing key is deleted — you’ll need the PIN again.")
        XCTAssertEqual(dialog.confirm, "Forget")
        XCTAssertEqual(dialog.cancel, "Cancel")
    }

    func testForgettingNamesEveryBindingItDrops() {
        let dialog = forgetDialog("mid:den", connections: [satellite(.connected, bound: ["a"])], slots: [pad("a", "DualSense")])
        XCTAssertEqual(dialog.message, """
        Its pairing key is deleted — you’ll need the PIN again.
        1 binding rides on it and will be dropped:
        · DualSense
        """)
    }

    func testForgettingAlsoNamesTheBindingsRememberedForPadsThatAreAway() {
        let dialog = forgetDialog(
            "mid:den",
            connections: [satellite(.connected, bound: ["a"])],
            slots: [pad("a", "DualSense")],
            remembered: ["mid:den": ["Xbox Wireless Controller"], "mid:loft": ["Pro"]]
        )
        XCTAssertEqual(dialog.message, """
        Its pairing key is deleted — you’ll need the PIN again.
        2 bindings ride on it and will be dropped:
        · DualSense
        · Xbox Wireless Controller
        """)
    }

    func testForgettingAMoonlightHostSaysTheHostKeepsItsOwnRecord() {
        let dialog = forgetDialog(host().id, connections: [host(bound: ["a", "b"])], slots: [pad("a", "Pro"), pad("b", "Joy-Con")])
        XCTAssertEqual(dialog.title, "Forget PC?")
        XCTAssertEqual(dialog.message, """
        Dish deletes its pairing and you will need the PIN again. PC keeps its own record of this device until you remove it there.
        2 bindings ride on it and will be dropped:
        · Pro
        · Joy-Con
        """)
    }
}
