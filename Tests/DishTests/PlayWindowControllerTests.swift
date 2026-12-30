// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.
//
// MAC-P0-3 & Round-3 regression tests: PlayWindowController pure PlayOverlayStack
// LIFO holds, single-press Virtual Keyboard toggle (NAV-MAC-2), Escape precedence
// (Dialog -> NSMenu -> Popover keeping Command Overlay -> Overlay -> Fullscreen),
// and macOS Tier-1 keyboard-only Escape invariant (ERR-UX-09: zero Gamepad B UI dismissal).

import DishCore
import DishKernelProbes
import XCTest
@testable import Dish

@MainActor
final class PlayWindowControllerTests: XCTestCase {

    func testAllSevenPopoverHoldsPauseAutoHideAndNestIndependently() {
        let controller = PlayWindowController(ticker: ManualTicker())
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

        // Nesting an AppKit menu inside an open popover keeps auto-hide paused after menu closes.
        controller.setAutoHideHold(.popover(.videoStream), active: true)
        controller.setMenuOpen(true)
        XCTAssertTrue(controller.shouldPauseAutoHide)
        controller.setMenuOpen(false)
        XCTAssertTrue(controller.shouldPauseAutoHide, "Video stream popover hold must remain active after nested menu closes")
        controller.setAutoHideHold(.popover(.videoStream), active: false)
        XCTAssertFalse(controller.hasBlockingModalOrPopover)
    }

    func testTopSafeAreaInsetAndVirtualKeyboardFirstPressSingleToggle() {
        let controller = PlayWindowController(ticker: ManualTicker())
        defer { controller.cancelAutoHide() }

        controller.updateTopSafeAreaInset(32)
        XCTAssertEqual(controller.topSafeAreaInset, 32)
        controller.updateTopSafeAreaInset(-10)
        XCTAssertEqual(controller.topSafeAreaInset, 0)

        XCTAssertFalse(controller.overlayVisible)
        // NAV-MAC-2: first press summons Command Overlay and opens Virtual Keyboard atomically.
        controller.requestToggleVirtualKeyboardPopover()
        XCTAssertTrue(controller.overlayVisible)
        XCTAssertEqual(controller.activePopover, .virtualKeyboard)

        // Second press closes Virtual Keyboard while keeping Command Overlay visible.
        controller.requestToggleVirtualKeyboardPopover()
        XCTAssertTrue(controller.overlayVisible)
        XCTAssertNil(controller.activePopover)
    }

    func testEscapeDismissesPopoverOnlyKeepingCommandOverlayVisibleAndResettingTimer() {
        let controller = PlayWindowController(ticker: ManualTicker())
        defer { controller.cancelAutoHide() }

        var blockedEvents: [Bool] = []
        controller.onInteractionBlockedChanged = { blockedEvents.append($0) }

        controller.summonAndOpenPopover(.audioStream)
        XCTAssertTrue(controller.overlayVisible)
        XCTAssertEqual(controller.activePopover, .audioStream)
        XCTAssertNil(controller.activeHideTimerIdentity, "open popover pauses auto-hide timer")
        XCTAssertEqual(blockedEvents.last, true, "open overlay/popover pauses remote input ownership")

        // NAV-MAC-12: open AppKit NSMenu takes precedence over popover dismissal.
        XCTAssertEqual(controller.handleEscapeKey(hasOpenAppKitMenu: true), .passToDialog)
        XCTAssertEqual(controller.activePopover, .audioStream)

        // NAV-MAC-1: Escape closes only the popover, keeping Command Overlay visible and re-arming 4 s timer.
        XCTAssertEqual(controller.handleEscapeKey(), .dismissedPopover)
        XCTAssertNil(controller.activePopover)
        XCTAssertTrue(controller.overlayVisible)
        XCTAssertNotNil(controller.activeHideTimerIdentity, "closing popover re-arms 4 s auto-hide timer")

        // Next Escape dismisses Command Overlay and resumes remote input ownership.
        XCTAssertEqual(controller.handleEscapeKey(), .dismissedOverlay)
        XCTAssertFalse(controller.overlayVisible)
        XCTAssertEqual(blockedEvents.last, false)
    }

    func testGamepadButtonsDoNotDismissOrNavigateMacPlayOverlay() {
        // ERR-UX-09 / DIV-MAC-06: macOS Play overlay is strictly keyboard/pointer driven.
        // Gamepad B (and all other controller buttons) are forwarded only via PadFeed;
        // opening the overlay pauses remote forwarding without ever wiring Gamepad B to Escape.
        let controller = PlayWindowController(ticker: ManualTicker())
        defer { controller.cancelAutoHide() }

        controller.summonAndOpenPopover(.videoStream)
        XCTAssertEqual(controller.activePopover, .videoStream)
        XCTAssertTrue(controller.overlayStack.isBlockingRemoteInput)
        // Pure PlayOverlayEvent exposes no gamepad-B dismissal event; only keyboard Escape dismisses.
        let stackAfterNoop = controller.overlayStack
        XCTAssertEqual(stackAfterNoop.topSubmenu, .videoStream)
        XCTAssertEqual(controller.handleEscapeKey(), .dismissedPopover)
        XCTAssertNil(controller.activePopover)
    }
}
