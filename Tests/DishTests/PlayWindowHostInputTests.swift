// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.
//
// M-04, M-05, M-11 tests: PlayKeyboardGate reserved shortcuts & chord suppression,
// Hold Esc 1.2 s tracker, balanced NSCursor visibility, and 150 ms top-edge dwell
// with MacBook Pro notch exclusion.

import AppKit
import DishCore
import DishEngine
import DishKernelProbes
import XCTest
@testable import Dish

final class PlayWindowHostInputTests: XCTestCase {

    func testPlayKeyboardGatePreservesReservedMacShortcutsWhenNotSwapped() {
        var gate = PlayKeyboardGate()
        let cmdShortcuts: [UInt16] = [12, 13, 46, 4, 43] // Q, W, M, H, comma
        for code in cmdShortcuts {
            XCTAssertEqual(
                gate.evaluateKeyDown(
                    keyCode: code,
                    flags: .command,
                    sessionMode: .desktop,
                    routesKeyboardToPc: true,
                    swapCommandControl: false
                ),
                .passToAppKitAfterReleaseKeys,
                "Command shortcut keyCode \(code) must pass to AppKit when swapCommandControl is off"
            )
        }
        XCTAssertEqual(
            gate.evaluateKeyDown(
                keyCode: 3, // F
                flags: [.control, .command],
                sessionMode: .desktop,
                routesKeyboardToPc: true,
                swapCommandControl: false
            ),
            .passToAppKitAfterReleaseKeys
        )
        // When swapCommandControl is on, Command+W forwards as Ctrl+W to the PC.
        XCTAssertEqual(
            gate.evaluateKeyDown(
                keyCode: 13,
                flags: .command,
                sessionMode: .desktop,
                routesKeyboardToPc: true,
                swapCommandControl: true
            ),
            .forwardKey
        )
    }

    func testPlayKeyboardGateSuppressesChordKeyUpsAndSupportsMenuEscape() {
        var gate = PlayKeyboardGate()
        // Control+Option+Shift+G toggles pointer lock in Game Mode and suppresses its keyUp.
        XCTAssertEqual(
            gate.evaluateKeyDown(
                keyCode: 5,
                flags: [.control, .option, .shift],
                sessionMode: .game,
                routesKeyboardToPc: true,
                swapCommandControl: false
            ),
            .togglePointerLock
        )
        XCTAssertEqual(gate.evaluateKeyUp(keyCode: 5, routesKeyboardToPc: true), .consumeSuppressed)
        XCTAssertTrue(gate.shouldSuppressFlagsChanged(flags: [.control]))
        XCTAssertTrue(gate.shouldSuppressFlagsChanged(flags: []))
        XCTAssertFalse(gate.shouldSuppressFlagsChanged(flags: []))

        // Shift+F10 and Menu (0x6E) summon overlay and suppress keyUp.
        XCTAssertEqual(
            gate.evaluateKeyDown(
                keyCode: 109,
                flags: .shift,
                sessionMode: .desktop,
                routesKeyboardToPc: true,
                swapCommandControl: false
            ),
            .toggleOverlay
        )
        XCTAssertEqual(gate.evaluateKeyUp(keyCode: 109, routesKeyboardToPc: true), .consumeSuppressed)

        XCTAssertEqual(
            gate.evaluateKeyDown(
                keyCode: 110,
                flags: [],
                sessionMode: .desktop,
                routesKeyboardToPc: true,
                swapCommandControl: false
            ),
            .toggleOverlay
        )
        XCTAssertEqual(gate.evaluateKeyUp(keyCode: 110, routesKeyboardToPc: true), .consumeSuppressed)
    }

    func testPlayEscapeHoldTrackerEmitsTapOnShortPressAndConsumesAfterHold() {
        var tracker = PlayEscapeHoldTracker()
        XCTAssertEqual(PlayEscapeHoldTracker.holdSeconds, 1.2)

        XCTAssertEqual(tracker.handleEscapeDown(isRepeat: false, modifiers: []), .armTimer)
        XCTAssertEqual(tracker.handleEscapeDown(isRepeat: true, modifiers: []), .consumeRepeat)
        XCTAssertEqual(tracker.handleEscapeUp(), .emitSyntheticTap(modifiers: []))

        XCTAssertEqual(tracker.handleEscapeDown(isRepeat: false, modifiers: .leftShift), .armTimer)
        XCTAssertTrue(tracker.handleTimerFired())
        XCTAssertFalse(tracker.handleTimerFired(), "Must fire once per hold")
        XCTAssertEqual(tracker.handleEscapeUp(), .consumeAfterHold)
    }

    @MainActor
    func testHoldingEscapeWhileThePcHasTheKeyboardOpensTheOverlayAfterTheHold() throws {
        let ticker = ManualTicker()
        let controller = PlayWindowController(ticker: ticker)
        var releases = 0
        let view = PlayWindowAnchorView(
            controller: controller,
            mailbox: ScreenFrameMailbox(),
            onUserClosed: {},
            onVisibilityChanged: { _, _ in },
            onKey: { _, _, _, _ in },
            onReleaseKeys: { releases += 1 },
            onPointerLockChanged: { _ in }
        )
        view.input.sessionMode = .desktop
        let escape = try XCTUnwrap(NSEvent.keyEvent(
            with: .keyDown,
            location: .zero,
            modifierFlags: [],
            timestamp: 0,
            windowNumber: 0,
            context: nil,
            characters: "\u{1B}",
            charactersIgnoringModifiers: "\u{1B}",
            isARepeat: false,
            keyCode: 53
        ))

        XCTAssertNil(view.handleLocalEvent(escape, in: NSWindow()), "the key belongs to the PC")
        ticker.advance(by: PlayEscapeHoldTracker.holdSeconds - 0.1)
        XCTAssertFalse(controller.overlayVisible)
        ticker.advance(by: 0.1)
        XCTAssertTrue(controller.overlayVisible)
        XCTAssertEqual(releases, 1)
    }

    func testPlayCursorVisibilityStateBalancesHideAndUnhideWithoutDrift() {
        var state = PlayCursorVisibilityState()
        func step(inside: Bool, overlay: Bool) -> PlayCursorVisibilityState.Transition {
            state.reconcile(
                pointerLockDisassociated: false,
                sessionMode: .desktop,
                cursorInsideSurface: inside,
                overlayVisible: overlay,
                hasBlockingModalOrPopover: false,
                isKeyWindow: true,
                remoteCursorVisible: true
            )
        }
        XCTAssertEqual(step(inside: true, overlay: false), .hide)
        // Reconciling same state again must not emit a duplicate hide.
        XCTAssertEqual(step(inside: true, overlay: false), .none)
        // Opening overlay unhides exactly once.
        XCTAssertEqual(step(inside: true, overlay: true), .unhide)
        // Leaving surface stays unhidden without duplicate unhide.
        XCTAssertEqual(step(inside: false, overlay: false), .none)
    }

    func testPlayTopEdgeHotspotEnforces150msDwellAndExcludesNotch() {
        XCTAssertEqual(PlayTopEdgeHotspot.dwellSeconds, 0.150, accuracy: 0.0001)
        let bounds = CGRect(x: 0, y: 0, width: 1280, height: 720)
        let notch = CGRect(x: 540, y: 690, width: 200, height: 30)

        XCTAssertTrue(PlayTopEdgeHotspot.contains(point: CGPoint(x: 350, y: 718), bounds: bounds, notchRect: notch))
        XCTAssertFalse(PlayTopEdgeHotspot.contains(point: CGPoint(x: 640, y: 718), bounds: bounds, notchRect: notch))
        XCTAssertFalse(PlayTopEdgeHotspot.contains(point: CGPoint(x: 350, y: 700), bounds: bounds, notchRect: notch))
        XCTAssertFalse(PlayTopEdgeHotspot.contains(point: CGPoint(x: 50, y: 718), bounds: bounds, notchRect: notch))
    }
}
