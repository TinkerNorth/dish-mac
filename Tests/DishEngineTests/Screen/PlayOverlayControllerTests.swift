// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishKernelProbes
import XCTest
@testable import DishEngine

/// Sub-millisecond unit tests for sibling `PlayOverlayController` driven purely by
/// `ManualClock` + `ManualTicker` (zero network, zero AppKit, zero real wall-clock sleep).
@MainActor
final class PlayOverlayControllerTests: XCTestCase {

    func testAutoHideFiresAfterFourSecondsAndPausesForHoldsAndVoiceOver() {
        let clock = ManualClock()
        let ticker = ManualTicker(clock: clock)
        var voiceOver = false
        var cursorHiddenCount = 0
        var blockedStates: [Bool] = []

        let controller = PlayOverlayController(
            clock: clock,
            ticker: ticker,
            isVoiceOverActive: { voiceOver }
        )
        controller.onInteractionBlockedChanged = { blockedStates.append($0) }
        controller.onAutoHideCursorRequested = { cursorHiddenCount += 1 }

        controller.noteFullScreenChanged(true)
        controller.summonOverlay()
        XCTAssertTrue(controller.overlayVisible)
        XCTAssertEqual(blockedStates.last, true)

        // Hover pauses auto-hide even past 4 seconds.
        controller.setHoveringOverlay(true)
        ticker.advance(by: 10.0)
        XCTAssertTrue(controller.overlayVisible)

        // Leaving hover re-arms 4 s timer; VoiceOver still keeps it open.
        voiceOver = true
        controller.setHoveringOverlay(false)
        ticker.advance(by: 10.0)
        XCTAssertTrue(controller.overlayVisible)

        // Disabling VoiceOver & signaling activity arms 4 s timer -> auto-hides cleanly.
        voiceOver = false
        controller.handlePointerActivity()
        ticker.advance(by: 3.5)
        XCTAssertTrue(controller.overlayVisible)
        ticker.advance(by: 1.0)
        XCTAssertFalse(controller.overlayVisible)
        XCTAssertEqual(blockedStates.last, false)
        XCTAssertEqual(cursorHiddenCount, 1)
    }

    func testDismissConfirmationIsIdempotentAndNeverDoublePopsCommandBar() {
        let clock = ManualClock()
        let ticker = ManualTicker(clock: clock)
        let controller = PlayOverlayController(clock: clock, ticker: ticker)

        controller.summonOverlay()
        controller.openConfirmation(.closeApp(appId: "hades", appName: "Hades II", viewerCount: 1))
        XCTAssertTrue(controller.isCloseDialogOpen)
        XCTAssertTrue(controller.overlayVisible)

        // First dismissal closes the confirmation dialog and leaves the command bar open.
        controller.dismissConfirmation()
        XCTAssertFalse(controller.isCloseDialogOpen)
        XCTAssertTrue(controller.overlayVisible)

        // Stale second dismissal (e.g. SwiftUI Binding.set(false) replay) is a safe no-op.
        controller.dismissConfirmation()
        XCTAssertTrue(controller.overlayVisible)
    }

    func testEscapePrecedenceWalksSubmenuThenCommandBarThenFullScreenExit() {
        let clock = ManualClock()
        let ticker = ManualTicker(clock: clock)
        let controller = PlayOverlayController(clock: clock, ticker: ticker)

        controller.noteFullScreenChanged(true)
        controller.summonAndOpenSubmenu(.videoStream)
        XCTAssertEqual(controller.activeSubmenu, .videoStream)

        XCTAssertEqual(controller.handleEscapeKey(hasOpenAppKitMenu: true), .passToDialog)
        XCTAssertEqual(controller.handleEscapeKey(), .dismissedPopover)
        XCTAssertNil(controller.activeSubmenu)
        XCTAssertTrue(controller.overlayVisible)

        XCTAssertEqual(controller.handleEscapeKey(), .dismissedOverlay)
        XCTAssertFalse(controller.overlayVisible)

        XCTAssertEqual(controller.handleEscapeKey(), .exitFullScreen)
    }
}
