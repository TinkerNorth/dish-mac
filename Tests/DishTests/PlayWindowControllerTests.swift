// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.
//
// MAC-P0-3 regression tests: PlayWindowController multi-popover auto-hide holds
// protect all 7 overlay popovers and nested AppKit menu holds without premature hiding.

import XCTest
@testable import Dish

@MainActor
final class PlayWindowControllerTests: XCTestCase {

    func testAllSevenPopoverHoldsPauseAutoHideAndNestIndependently() {
        let controller = PlayWindowController()
        defer { controller.cancelAutoHide() }

        controller.summonOverlay()
        XCTAssertFalse(controller.hasBlockingModalOrPopover)

        for kind in PlayOverlayPopoverKind.allCases {
            controller.setAutoHideHold(.popover(kind), active: true)
            XCTAssertTrue(controller.hasBlockingModalOrPopover, "\(kind) must block auto-hide")
            XCTAssertTrue(controller.shouldPauseAutoHide, "\(kind) must pause 4 s auto-hide timer")
            XCTAssertNil(controller.activeHideTimerIdentity, "\(kind) open must cancel hide timer")
            controller.setAutoHideHold(.popover(kind), active: false)
            XCTAssertFalse(controller.hasBlockingModalOrPopover)
        }

        // Nesting an AppKit menu inside an open popover must keep auto-hide paused after menu closes.
        controller.setAutoHideHold(.popover(.quality), active: true)
        controller.setMenuOpen(true)
        XCTAssertTrue(controller.shouldPauseAutoHide)
        controller.setMenuOpen(false)
        XCTAssertTrue(controller.shouldPauseAutoHide, "Quality popover hold must remain active after nested menu closes")
        controller.setAutoHideHold(.popover(.quality), active: false)
        XCTAssertFalse(controller.hasBlockingModalOrPopover)
    }

    func testTopSafeAreaInsetAndVirtualKeyboardToggleRequest() {
        let controller = PlayWindowController()
        defer { controller.cancelAutoHide() }

        controller.updateTopSafeAreaInset(32)
        XCTAssertEqual(controller.topSafeAreaInset, 32)
        controller.updateTopSafeAreaInset(-10)
        XCTAssertEqual(controller.topSafeAreaInset, 0)

        XCTAssertFalse(controller.overlayVisible)
        controller.requestToggleVirtualKeyboardPopover()
        XCTAssertTrue(controller.overlayVisible)
        XCTAssertTrue(controller.requestToggleVirtualKeyboard)
    }
}
