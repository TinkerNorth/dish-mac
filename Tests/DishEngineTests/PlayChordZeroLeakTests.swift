// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.
//
// M-10 regression tests: zero-leak Hold Start 800 ms, LB+RB+Select+Start
// overlay chord, Desktop Mode virtual mouse/D-Pad/Y-keyboard mapper, and
// PadFeed Desktop Mode wire report suppression.

import DishCore
import Foundation
import XCTest
@testable import DishEngine

final class PlayChordZeroLeakTests: XCTestCase {

    func testHoldStartSuppressorZeroLeakAndShortTapSyntheticEmission() {
        var suppressor = HoldStartSuppressor()
        let startDown = GamepadReport(buttons: WireButton.start.bit)
        let released = GamepadReport(buttons: 0)

        // Short press (< 800 ms): never leaks Start while held; emits synthetic tap on release.
        let r1 = suppressor.filter(report: startDown, nowNs: 1_000_000_000)
        XCTAssertEqual(r1.wireReport.buttons & WireButton.start.bit, 0)
        XCTAssertFalse(r1.modeToggled)
        XCTAssertFalse(r1.emitSyntheticTap)

        let r2 = suppressor.filter(report: released, nowNs: 1_300_000_000)
        XCTAssertTrue(r2.emitSyntheticTap)
        XCTAssertFalse(r2.modeToggled)

        // Long hold (>= 800 ms): fires mode toggle once, zero leaked Start, no tap on release.
        _ = suppressor.filter(report: startDown, nowNs: 2_000_000_000)
        let r3 = suppressor.filter(report: startDown, nowNs: 2_850_000_000)
        XCTAssertEqual(r3.wireReport.buttons & WireButton.start.bit, 0)
        XCTAssertTrue(r3.modeToggled)

        let r4 = suppressor.filter(report: released, nowNs: 2_950_000_000)
        XCTAssertFalse(r4.emitSyntheticTap)
        XCTAssertFalse(r4.modeToggled)
    }

    func testOverlayChordDetectorStripsAllFourButtonsAndFiresOncePerPress() {
        var detector = OverlayChordDetector()
        let chord = GamepadReport(buttons: OverlayChordDetector.chordMask | WireButton.faceA.bit)
        let first = detector.filter(report: chord)
        XCTAssertTrue(first.triggered)
        XCTAssertEqual(first.wireReport.buttons, WireButton.faceA.bit)

        let repeated = detector.filter(report: chord)
        XCTAssertFalse(repeated.triggered)
        XCTAssertEqual(repeated.wireReport.buttons, WireButton.faceA.bit)

        let partial = detector.filter(report: GamepadReport(buttons: WireButton.start.bit))
        XCTAssertFalse(partial.triggered)
        XCTAssertEqual(partial.wireReport.buttons, 0, "Partial release stays stripped until all 4 lift")

        let cleared = detector.filter(report: GamepadReport(buttons: 0))
        XCTAssertFalse(cleared.triggered)
        XCTAssertTrue(detector.filter(report: chord).triggered)
    }

    func testDesktopVirtualMouseMapperMapsSticksButtonsDpadAndYEdge() {
        var mapper = DesktopVirtualMouseMapper()
        let report = GamepadReport(
            buttons: WireButton.faceA.bit | WireButton.faceY.bit | WireButton.leftShoulder.bit | 0x0001,
            lt: 200,
            rt: 0,
            lx: 0,
            ly: 25000,
            rx: 32000,
            ry: -32000
        )
        let frame1 = mapper.map(report: report)
        XCTAssertGreaterThan(frame1.dx, 0)
        XCTAssertGreaterThan(frame1.dy, 0)
        XCTAssertGreaterThan(frame1.scrollV, 0)
        XCTAssertTrue(frame1.buttons.contains(.left))
        XCTAssertTrue(frame1.buttons.contains(.right))
        XCTAssertTrue(frame1.buttons.contains(.back))
        XCTAssertEqual(frame1.dpadMask, 0x01)
        XCTAssertTrue(frame1.toggleVirtualKeyboard)

        let frame2 = mapper.map(report: report)
        XCTAssertFalse(frame2.toggleVirtualKeyboard, "Y virtual keyboard toggle must be rising-edge only")
    }

    func testPadFeedInDesktopModeSuppressesGamepadWireReports() {
        let sink = RecordingSink()
        let feed = PadFeed(deviceId: "pad-desktop", lastInputMs: AtomicInt(), sent: AtomicCounter())
        feed.post(route: Route(sink: sink, flags: ForwardingFlags()))
        feed.setPlayChordMode(active: true, desktopMode: true, wakeRelay: nil)

        feed.publishIfChanged(GamepadReport(buttons: WireButton.faceA.bit, rx: 16000))
        feed.publishIfChanged(GamepadReport(buttons: WireButton.faceB.bit, rx: 20000))
        XCTAssertEqual(sink.sentCount.current(), 1, "Desktop Mode emits a single .released flush then suppresses all wire reports")
        XCTAssertEqual(feed.record.read()?.filtered?.buttons, WireButton.faceB.bit)
    }
}

private final class RecordingSink: InputSink, Sendable {
    let sentCount = AtomicCounter()
    func sendReport(_: GamepadReport) {
        sentCount.increment()
    }

    func sendMotion(_: MotionSample, timestampDeltaUs _: UInt32) {}
    func sendTouchpad(sample _: TouchpadSample, eventTimeMs _: UInt32, scrollV _: Int16) {}
    func sendBattery(level _: UInt8, status _: BatteryStatus) {}
}
