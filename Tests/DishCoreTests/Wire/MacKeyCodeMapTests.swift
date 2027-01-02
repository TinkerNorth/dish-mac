// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import XCTest

/// Complete table and modifier-swap tests for `MacKeyCodeMap`, `SpecialKeyChord`,
/// and `VirtualKeyboardKey`.
final class MacKeyCodeMapTests: XCTestCase {

    func testSpecialKeyChordsEmitNonEmptyHidSteps() {
        for chord in SpecialKeyChord.allCases {
            XCTAssertFalse(chord.steps.isEmpty, "\(chord.rawValue) must emit at least one HID step")
            XCTAssertGreaterThan(chord.steps[0].hidUsage, 0)
        }
        XCTAssertEqual(SpecialKeyChord.ctrlAltDel.steps[0].modifiers, [.leftControl, .leftAlt])
        XCTAssertEqual(SpecialKeyChord.altTab.steps[0].modifiers, .leftAlt)
    }

    func testCmdCtrlSwapAndMoonlightModifierBitMapping() {
        XCTAssertEqual(MacKeyCodeMap.hidUsage(forMacKeyCode: 0x37, swapCmdCtrl: false), 0x00E3)
        XCTAssertEqual(MacKeyCodeMap.hidUsage(forMacKeyCode: 0x37, swapCmdCtrl: true), 0x00E0)
        XCTAssertEqual(MacKeyCodeMap.hidUsage(forMacKeyCode: 0x36, swapCmdCtrl: true), 0x00E4)
        XCTAssertEqual(MacKeyCodeMap.hidUsage(forMacKeyCode: 0x3B, swapCmdCtrl: true), 0x00E3)
        XCTAssertEqual(MacKeyCodeMap.hidUsage(forMacKeyCode: 0x3E, swapCmdCtrl: true), 0x00E7)
        XCTAssertEqual(MacKeyCodeMap.hidUsage(forMacKeyCode: 0x00, swapCmdCtrl: true), 0x0004)
        XCTAssertNil(MacKeyCodeMap.hidUsage(forMacKeyCode: 0xFFFF, swapCmdCtrl: false))

        XCTAssertEqual(MacKeyCodeMap.win32VirtualKey(forHidUsage: 0x04), 0x41)
        XCTAssertNil(MacKeyCodeMap.win32VirtualKey(forHidUsage: 0xFFFF))

        XCTAssertEqual(MacKeyCodeMap.moonlightModifiers(from: []), 0)
        XCTAssertEqual(MacKeyCodeMap.moonlightModifiers(from: .rightShift), 0x01)
        XCTAssertEqual(MacKeyCodeMap.moonlightModifiers(from: .rightControl), 0x02)
        XCTAssertEqual(MacKeyCodeMap.moonlightModifiers(from: .rightAlt), 0x04)
        XCTAssertEqual(MacKeyCodeMap.moonlightModifiers(from: .rightMeta), 0x08)
        XCTAssertEqual(MacKeyCodeMap.moonlightModifiers(from: [.leftShift, .leftControl, .leftAlt, .leftMeta]), 0x0F)

        let key = VirtualKeyboardKey(id: "esc", label: "Esc", hidUsage: 0x29, modifierBit: nil, isWide: true)
        XCTAssertEqual(key.id, "esc")
        XCTAssertTrue(key.isWide)
    }
}
