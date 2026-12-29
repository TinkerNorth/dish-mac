// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import CoreGraphics
import DishCore
import XCTest
@testable import Dish

/// Verifies the pure 2-finger trackpad back-swipe recognizer (K-5):
/// horizontal dominance, RTL mirroring, momentum suppression, and one-shot fire.
final class SwipeBackMonitorTests: XCTestCase {

    func testHorizontalSwipeTriggersOncePerGestureInLtr() {
        var recognizer = SwipeBackRecognizer()
        XCTAssertFalse(recognizer.consume(
            deltaX: 25,
            deltaY: 2,
            hasPreciseDeltas: true,
            isMomentum: false,
            phaseBegan: true,
            phaseChanged: false,
            phaseEndedOrCancelled: false,
            isRTL: false
        ))
        XCTAssertTrue(recognizer.consume(
            deltaX: 40,
            deltaY: 3,
            hasPreciseDeltas: true,
            isMomentum: false,
            phaseBegan: false,
            phaseChanged: true,
            phaseEndedOrCancelled: false,
            isRTL: false
        ))
        XCTAssertFalse(recognizer.consume(
            deltaX: 30,
            deltaY: 0,
            hasPreciseDeltas: true,
            isMomentum: false,
            phaseBegan: false,
            phaseChanged: true,
            phaseEndedOrCancelled: false,
            isRTL: false
        ), "never fires twice in one gesture")
        XCTAssertFalse(recognizer.consume(
            deltaX: 0,
            deltaY: 0,
            hasPreciseDeltas: true,
            isMomentum: false,
            phaseBegan: false,
            phaseChanged: false,
            phaseEndedOrCancelled: true,
            isRTL: false
        ))
    }

    func testRtlMirrorsSwipeDirection() {
        var recognizer = SwipeBackRecognizer()
        XCTAssertFalse(recognizer.consume(
            deltaX: 80,
            deltaY: 0,
            hasPreciseDeltas: true,
            isMomentum: false,
            phaseBegan: true,
            phaseChanged: false,
            phaseEndedOrCancelled: false,
            isRTL: true
        ), "positive deltaX is forward in RTL, not back")
        XCTAssertTrue(recognizer.consume(
            deltaX: -80,
            deltaY: 0,
            hasPreciseDeltas: true,
            isMomentum: false,
            phaseBegan: true,
            phaseChanged: false,
            phaseEndedOrCancelled: false,
            isRTL: true
        ))
    }

    func testIgnoresVerticalScrollMouseWheelAndMomentum() {
        var recognizer = SwipeBackRecognizer()
        XCTAssertFalse(recognizer.consume(
            deltaX: 70,
            deltaY: 70,
            hasPreciseDeltas: true,
            isMomentum: false,
            phaseBegan: true,
            phaseChanged: false,
            phaseEndedOrCancelled: false,
            isRTL: false
        ), "diagonal/vertical scroll never triggers")
        XCTAssertFalse(recognizer.consume(
            deltaX: 90,
            deltaY: 0,
            hasPreciseDeltas: false,
            isMomentum: false,
            phaseBegan: true,
            phaseChanged: false,
            phaseEndedOrCancelled: false,
            isRTL: false
        ), "notched mouse wheel never triggers")
        XCTAssertFalse(recognizer.consume(
            deltaX: 90,
            deltaY: 0,
            hasPreciseDeltas: true,
            isMomentum: true,
            phaseBegan: true,
            phaseChanged: false,
            phaseEndedOrCancelled: false,
            isRTL: false
        ), "momentum scroll never triggers")
    }

    func testCanSwipeBackSuppressesAtRootWelcomeCustomSheetLeaveGuardAndApplyOverlay() {
        let pushed = NavigationState(destination: .controllers, path: [.controller(slotId: "p1")])
        XCTAssertTrue(canSwipeBack(navigation: pushed, customConnectionPresented: false, applyProgress: .idle))
        XCTAssertFalse(canSwipeBack(navigation: NavigationState(), customConnectionPresented: false, applyProgress: .idle))
        XCTAssertFalse(
            canSwipeBack(
                navigation: NavigationState(path: [.diagnostics], showingWelcome: true),
                customConnectionPresented: false,
                applyProgress: .idle
            )
        )
        XCTAssertFalse(canSwipeBack(navigation: pushed, customConnectionPresented: true, applyProgress: .idle))
        XCTAssertFalse(
            canSwipeBack(
                navigation: pushed,
                customConnectionPresented: false,
                applyProgress: .running(.binding)
            )
        )
        XCTAssertFalse(
            canSwipeBack(
                navigation: pushed,
                customConnectionPresented: false,
                applyProgress: .done
            )
        )
        XCTAssertFalse(
            canSwipeBack(
                navigation: NavigationState(path: [.controller(slotId: "p1")], pendingLeaveGuard: .pop),
                customConnectionPresented: false,
                applyProgress: .idle
            )
        )
    }

    func testCanSwipeBackInWindowRejectsPlayWindowAndAllowsMainWindow() {
        XCTAssertTrue(
            canSwipeBackInWindow(
                windowIdentifier: DishWindowIdentifier.main,
                hasAttachedSheet: false,
                sampleWindowNumber: 1,
                keyWindowNumber: 1
            )
        )
        XCTAssertFalse(
            canSwipeBackInWindow(
                windowIdentifier: DishWindowIdentifier.play,
                hasAttachedSheet: false,
                sampleWindowNumber: 1,
                keyWindowNumber: 1
            )
        )
        XCTAssertFalse(
            canSwipeBackInWindow(
                windowIdentifier: nil,
                hasAttachedSheet: false,
                sampleWindowNumber: 1,
                keyWindowNumber: 1
            )
        )
        XCTAssertFalse(
            canSwipeBackInWindow(
                windowIdentifier: DishWindowIdentifier.main,
                hasAttachedSheet: true,
                sampleWindowNumber: 1,
                keyWindowNumber: 1
            )
        )
        XCTAssertFalse(
            canSwipeBackInWindow(
                windowIdentifier: DishWindowIdentifier.main,
                hasAttachedSheet: false,
                sampleWindowNumber: 2,
                keyWindowNumber: 1
            )
        )
    }
}
