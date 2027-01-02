// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import XCTest

/// Deterministic unit tests for `HoldStartSuppressor`, `OverlayChordDetector`,
/// and `DesktopVirtualMouseMapper` (`PlayGamepadChordLogic`).
final class PlayGamepadChordLogicTests: XCTestCase {

    func testHoldStartSuppressorShortTapHoldExpiryAndReset() {
        var suppressor = HoldStartSuppressor()
        let startDown = GamepadReport(buttons: WireButton.start.bit | WireButton.faceA.bit)
        let released = GamepadReport(buttons: WireButton.faceA.bit)

        // Short press emits synthetic tap on release with zero Start leaked while held.
        let r1 = suppressor.filter(report: startDown, nowNs: 1000)
        XCTAssertEqual(r1.wireReport.buttons & WireButton.start.bit, 0)
        XCTAssertFalse(r1.modeToggled)
        XCTAssertFalse(suppressor.pollHoldExpiry(nowNs: 500_000_000))
        let r2 = suppressor.filter(report: released, nowNs: 500_000_000)
        XCTAssertTrue(r2.emitSyntheticTap)
        XCTAssertFalse(r2.modeToggled)

        // Idle release does nothing.
        XCTAssertFalse(suppressor.filter(report: released, nowNs: 600_000_000).emitSyntheticTap)

        // Long hold fires mode toggle once and suppresses synthetic tap on release.
        _ = suppressor.filter(report: startDown, nowNs: 1_000_000_000)
        let rHold = suppressor.filter(report: startDown, nowNs: 1_900_000_000)
        XCTAssertTrue(rHold.modeToggled)
        XCTAssertFalse(suppressor.filter(report: startDown, nowNs: 2_000_000_000).modeToggled)
        XCTAssertFalse(suppressor.filter(report: released, nowNs: 2_100_000_000).emitSyntheticTap)

        // Poll-based hold expiry when no reports arrive while held still.
        _ = suppressor.filter(report: startDown, nowNs: 3_000_000_000)
        XCTAssertTrue(suppressor.pollHoldExpiry(nowNs: 3_900_000_000))
        XCTAssertFalse(suppressor.pollHoldExpiry(nowNs: 4_000_000_000))
        suppressor.reset()
        XCTAssertFalse(suppressor.pollHoldExpiry(nowNs: 5_000_000_000))
    }

    func testOverlayChordDetectorTriggersOnceAndMasksPartialRelease() {
        var detector = OverlayChordDetector()
        let full = GamepadReport(buttons: OverlayChordDetector.chordMask | WireButton.faceA.bit)
        let partial = GamepadReport(buttons: WireButton.leftShoulder.bit | WireButton.faceA.bit)
        let idle = GamepadReport(buttons: WireButton.faceA.bit)

        let first = detector.filter(report: full)
        XCTAssertTrue(first.triggered)
        XCTAssertEqual(first.wireReport.buttons, WireButton.faceA.bit)
        XCTAssertFalse(detector.filter(report: full).triggered)

        let stillHeld = detector.filter(report: partial)
        XCTAssertFalse(stillHeld.triggered)
        XCTAssertEqual(stillHeld.wireReport.buttons, WireButton.faceA.bit)

        XCTAssertEqual(detector.filter(report: idle).wireReport.buttons, WireButton.faceA.bit)
        XCTAssertTrue(detector.filter(report: full).triggered)
        detector.reset()
        XCTAssertTrue(detector.filter(report: full).triggered)
    }

    func testDesktopVirtualMouseMapperCurvesSticksButtonsScrollAndEdgeYToggle() {
        var mapper = DesktopVirtualMouseMapper()
        let rest = mapper.map(report: GamepadReport(lx: 500, ly: -500, rx: 1000, ry: -1000))
        XCTAssertFalse(rest.hasMotion)
        XCTAssertEqual(rest.buttons, [])
        XCTAssertFalse(rest.toggleVirtualKeyboard)

        let activeReport = GamepadReport(
            buttons: WireButton.faceA.bit | WireButton.faceB.bit | WireButton.faceX.bit
                | WireButton.faceY.bit | WireButton.leftShoulder.bit | WireButton.rightShoulder.bit | 0x0005,
            lt: 200,
            rt: 200,
            lx: 32767,
            ly: -32767,
            rx: 32767,
            ry: -32767
        )
        let frame1 = mapper.map(report: activeReport)
        XCTAssertTrue(frame1.hasMotion)
        XCTAssertGreaterThan(frame1.dx, 0)
        XCTAssertGreaterThan(frame1.dy, 0)
        XCTAssertEqual(frame1.buttons, [.left, .right, .middle, .back, .forward])
        XCTAssertEqual(frame1.dpadMask, 0x05)
        XCTAssertTrue(frame1.toggleVirtualKeyboard)

        // Holding Y does not re-trigger until released or reset.
        XCTAssertFalse(mapper.map(report: activeReport).toggleVirtualKeyboard)
        mapper.reset()
        XCTAssertTrue(mapper.map(report: activeReport).toggleVirtualKeyboard)
    }
}
