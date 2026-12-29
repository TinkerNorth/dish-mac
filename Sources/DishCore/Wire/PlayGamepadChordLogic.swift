// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.
//
// Zero-allocation pure state machines for Play Window gamepad chords and
// Desktop Mode virtual mouse mapping (D-99, D-108):
// - Hold Start >= 800 ms toggles Game / Desktop Mode with 0 leaked Start packets.
// - Short Start press (< 800 ms) emits a clean synthetic Start tap on release.
// - LB + RB + Select + Start toggles the Command Overlay with 0 leaked buttons.
// - Desktop Mode maps full virtual mouse, scroll, buttons 1-5, D-Pad arrows, and Y virtual keyboard.

import Foundation

/// Outcome of filtering one gamepad report through `HoldStartSuppressor`.
public struct HoldStartFilterResult: Equatable, Sendable {
    public var wireReport: GamepadReport
    public var emitSyntheticTap: Bool
    public var modeToggled: Bool

    public init(wireReport: GamepadReport, emitSyntheticTap: Bool = false, modeToggled: Bool = false) {
        self.wireReport = wireReport
        self.emitSyntheticTap = emitSyntheticTap
        self.modeToggled = modeToggled
    }
}

/// Zero-allocation Start-button hold suppressor executed directly on `PadFeed`'s
/// publishing path so `Hold Start 800 ms` never leaks Start into the active game.
public struct HoldStartSuppressor: Equatable, Sendable {
    public static let holdThresholdNs: UInt64 = 800_000_000
    public static let startBit: UInt16 = WireButton.start.bit

    private var startPressedSinceNs: UInt64?
    private var holdFired = false

    public init() {}

    public mutating func reset() {
        startPressedSinceNs = nil
        holdFired = false
    }

    public mutating func filter(report: GamepadReport, nowNs: UInt64) -> HoldStartFilterResult {
        let startDown = (report.buttons & Self.startBit) != 0
        var wire = report
        wire.buttons &= ~Self.startBit

        if startDown {
            guard let since = startPressedSinceNs else {
                startPressedSinceNs = nowNs
                holdFired = false
                return HoldStartFilterResult(wireReport: wire)
            }
            if !holdFired, nowNs >= since, (nowNs &- since) >= Self.holdThresholdNs {
                holdFired = true
                return HoldStartFilterResult(wireReport: wire, modeToggled: true)
            }
            return HoldStartFilterResult(wireReport: wire)
        }

        guard startPressedSinceNs != nil else {
            return HoldStartFilterResult(wireReport: report)
        }
        let wasHold = holdFired
        startPressedSinceNs = nil
        holdFired = false
        return HoldStartFilterResult(wireReport: wire, emitSyntheticTap: !wasHold)
    }

    /// Evaluates elapsed hold duration when no new HID reports arrive while Start is held still.
    public mutating func pollHoldExpiry(nowNs: UInt64) -> Bool {
        guard let since = startPressedSinceNs, !holdFired, nowNs >= since else {
            return false
        }
        if (nowNs &- since) >= Self.holdThresholdNs {
            holdFired = true
            return true
        }
        return false
    }
}

/// Edge-triggered D-108 overlay summon chord (`LB + RB + Select + Start`) with zero button leak.
public struct OverlayChordDetector: Equatable, Sendable {
    public static let chordMask: UInt16 = WireButton.leftShoulder.bit
        | WireButton.rightShoulder.bit
        | WireButton.back.bit
        | WireButton.start.bit

    private var latched = false

    public init() {}

    public mutating func reset() {
        latched = false
    }

    public mutating func filter(report: GamepadReport) -> (wireReport: GamepadReport, triggered: Bool) {
        let allDown = (report.buttons & Self.chordMask) == Self.chordMask
        if allDown {
            var stripped = report
            stripped.buttons &= ~Self.chordMask
            let fire = !latched
            latched = true
            return (stripped, fire)
        }
        if latched {
            let anyChordDown = (report.buttons & Self.chordMask) != 0
            if anyChordDown {
                var stripped = report
                stripped.buttons &= ~Self.chordMask
                return (stripped, false)
            }
            latched = false
        }
        return (report, false)
    }
}

/// Full Desktop Mode controller-to-pointer/keyboard button state (D-99).
public struct DesktopVirtualMouseFrame: Equatable, Sendable {
    public var dx: Int16
    public var dy: Int16
    public var scrollH: Int16
    public var scrollV: Int16
    public var buttons: PointerButtonMask
    public var dpadMask: UInt8
    public var toggleVirtualKeyboard: Bool

    public var hasMotion: Bool {
        dx != 0 || dy != 0 || scrollH != 0 || scrollV != 0
    }

    public init(
        dx: Int16 = 0,
        dy: Int16 = 0,
        scrollH: Int16 = 0,
        scrollV: Int16 = 0,
        buttons: PointerButtonMask = [],
        dpadMask: UInt8 = 0,
        toggleVirtualKeyboard: Bool = false
    ) {
        self.dx = dx
        self.dy = dy
        self.scrollH = scrollH
        self.scrollV = scrollV
        self.buttons = buttons
        self.dpadMask = dpadMask
        self.toggleVirtualKeyboard = toggleVirtualKeyboard
    }
}

/// Stateful D-99 Desktop Mode controller mapper (sticks, A/R2, B/L2, X, Y, LB, RB, D-Pad).
public struct DesktopVirtualMouseMapper: Equatable, Sendable {
    public static let triggerClickThreshold: UInt8 = 128
    public static let defaultDeadzone = 4000
    public static let dpadArrowUsages: [(bit: UInt8, hidUsage: UInt16)] = [
        (0x01, 0x0052), // Up
        (0x02, 0x0051), // Down
        (0x04, 0x0050), // Left
        (0x08, 0x004F) // Right
    ]

    private var lastYPressed = false

    public init() {}

    public mutating func reset() {
        lastYPressed = false
    }

    public mutating func map(
        report: GamepadReport,
        deadzone: Int = DesktopVirtualMouseMapper.defaultDeadzone,
        cursorSpeed: Double = 3.5,
        scrollSpeed: Double = 6.0
    ) -> DesktopVirtualMouseFrame {
        let dx = Int16(clamping: Int((Self.curvedAxis(report.rx, deadzone: deadzone) * cursorSpeed).rounded()))
        let dy = Int16(clamping: Int((-Self.curvedAxis(report.ry, deadzone: deadzone) * cursorSpeed).rounded()))
        let scrollH = Int16(clamping: Int((Self.curvedAxis(report.lx, deadzone: deadzone) * scrollSpeed).rounded()))
        let scrollV = Int16(clamping: Int((Self.curvedAxis(report.ly, deadzone: deadzone) * scrollSpeed).rounded()))

        var buttons: PointerButtonMask = []
        if (report.buttons & WireButton.faceA.bit) != 0 || report.rt >= Self.triggerClickThreshold {
            buttons.insert(.left)
        }
        if (report.buttons & WireButton.faceB.bit) != 0 || report.lt >= Self.triggerClickThreshold {
            buttons.insert(.right)
        }
        if (report.buttons & WireButton.faceX.bit) != 0 {
            buttons.insert(.middle)
        }
        if (report.buttons & WireButton.leftShoulder.bit) != 0 {
            buttons.insert(.back)
        }
        if (report.buttons & WireButton.rightShoulder.bit) != 0 {
            buttons.insert(.forward)
        }

        let yPressed = (report.buttons & WireButton.faceY.bit) != 0
        let toggleKeyboard = yPressed && !lastYPressed
        lastYPressed = yPressed

        let dpadMask = UInt8(truncatingIfNeeded: report.buttons & 0x000F)
        return DesktopVirtualMouseFrame(
            dx: dx,
            dy: dy,
            scrollH: scrollH,
            scrollV: scrollV,
            buttons: buttons,
            dpadMask: dpadMask,
            toggleVirtualKeyboard: toggleKeyboard
        )
    }

    private static func curvedAxis(_ raw: Int16, deadzone: Int) -> Double {
        let value = Int(raw)
        guard abs(value) > deadzone else { return 0 }
        let scaled = Double(abs(value) - deadzone) / Double(32767 - deadzone)
        return copysign(scaled * scaled, Double(value))
    }
}
