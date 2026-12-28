// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.
//
// Pure testable state machines for macOS Play Window keyboard interception,
// Hold Esc 1.2 s escape hatch (D-99), Shift+F10 / Menu escape (D-96),
// balanced NSCursor visibility (M-05), and stable window identifiers (M-07).

import AppKit
import DishCore
import Foundation

/// Stable AppKit identifiers isolating main-window gestures from the Play window (M-07).
enum DishWindowIdentifier {
    static let main = NSUserInterfaceItemIdentifier("dish.window.main")
    static let play = NSUserInterfaceItemIdentifier("dish.window.play")
}

/// Decision produced by `PlayKeyboardGate` for a local `keyDown` or `keyUp` event.
enum PlayKeyboardDecision: Equatable, Sendable {
    case passToAppKitAfterReleaseKeys
    case toggleOverlay
    case togglePointerLock
    case handleEscapeWhileCapturing
    case forwardKey
    case consumeSuppressed
    case summonOverlayAndPass
    case handleEscapeNoCapture
    case passUnchanged
}

/// Pure keyboard routing gate preserving macOS app shortcuts (`⌘Q/⌘W/⌃⌘F/⌘M/⌘H/⌘,`),
/// suppressing `⌃⌥⇧G` & `⌥⌘O` & `Shift+F10`/`Menu` keyUp leaks, and enforcing D-96/D-99 escapes.
struct PlayKeyboardGate: Equatable, Sendable {
    private static let keyCodeO: UInt16 = 31
    private static let keyCodeG: UInt16 = 5
    private static let keyCodeQ: UInt16 = 12
    private static let keyCodeW: UInt16 = 13
    private static let keyCodeM: UInt16 = 46
    private static let keyCodeH: UInt16 = 4
    private static let keyCodeComma: UInt16 = 43
    private static let keyCodeF: UInt16 = 3
    private static let keyCodeTab: UInt16 = 48
    private static let keyCodeEscape: UInt16 = 53
    private static let keyCodeF10: UInt16 = 109
    private static let keyCodeMenu: UInt16 = 110

    private static let reservedCommandOnlyKeyCodes: Set<UInt16> = [
        keyCodeQ, keyCodeW, keyCodeM, keyCodeH, keyCodeComma
    ]

    private var suppressedKeyCodesUntilKeyUp: Set<UInt16> = []
    private(set) var suppressNextFlagsChangedAfterChord = false

    mutating func reset() {
        suppressedKeyCodesUntilKeyUp.removeAll()
        suppressNextFlagsChangedAfterChord = false
    }

    mutating func evaluateKeyDown(
        keyCode: UInt16,
        flags: NSEvent.ModifierFlags,
        sessionMode: ScreenSessionMode,
        routesKeyboardToPc: Bool,
        swapCommandControl: Bool
    ) -> PlayKeyboardDecision {
        let cleanFlags = flags.intersection(.deviceIndependentFlagsMask)

        if !swapCommandControl, isReservedMacShortcut(keyCode: keyCode, flags: cleanFlags) {
            return .passToAppKitAfterReleaseKeys
        }
        if keyCode == Self.keyCodeO, cleanFlags == [.option, .command] {
            suppressedKeyCodesUntilKeyUp.insert(keyCode)
            suppressNextFlagsChangedAfterChord = true
            return .toggleOverlay
        }
        if keyCode == Self.keyCodeG, cleanFlags == [.control, .option, .shift], sessionMode == .game {
            suppressedKeyCodesUntilKeyUp.insert(keyCode)
            suppressNextFlagsChangedAfterChord = true
            return .togglePointerLock
        }
        if isOverlayMenuEscape(keyCode: keyCode, flags: cleanFlags) {
            suppressedKeyCodesUntilKeyUp.insert(keyCode)
            suppressNextFlagsChangedAfterChord = true
            return .toggleOverlay
        }
        if routesKeyboardToPc {
            if keyCode == Self.keyCodeEscape {
                return .handleEscapeWhileCapturing
            }
            return .forwardKey
        }
        if keyCode == Self.keyCodeTab {
            return .summonOverlayAndPass
        }
        if keyCode == Self.keyCodeEscape {
            return .handleEscapeNoCapture
        }
        return .passUnchanged
    }

    mutating func evaluateKeyUp(keyCode: UInt16, routesKeyboardToPc: Bool) -> PlayKeyboardDecision {
        if suppressedKeyCodesUntilKeyUp.remove(keyCode) != nil {
            return .consumeSuppressed
        }
        return routesKeyboardToPc ? .forwardKey : .passUnchanged
    }

    mutating func shouldSuppressFlagsChanged(flags: NSEvent.ModifierFlags) -> Bool {
        guard suppressNextFlagsChangedAfterChord else { return false }
        let clean = flags.intersection(.deviceIndependentFlagsMask)
        if clean.isEmpty {
            suppressNextFlagsChangedAfterChord = false
        }
        return true
    }

    mutating func suppressKeyUp(for keyCode: UInt16) {
        suppressedKeyCodesUntilKeyUp.insert(keyCode)
    }

    private func isReservedMacShortcut(keyCode: UInt16, flags: NSEvent.ModifierFlags) -> Bool {
        if flags == .command, Self.reservedCommandOnlyKeyCodes.contains(keyCode) {
            return true
        }
        if keyCode == Self.keyCodeF, flags == [.control, .command] {
            return true
        }
        return false
    }

    private func isOverlayMenuEscape(keyCode: UInt16, flags: NSEvent.ModifierFlags) -> Bool {
        if keyCode == Self.keyCodeF10, flags == .shift {
            return true
        }
        return keyCode == Self.keyCodeMenu && flags.isEmpty
    }
}

/// Pure state machine for D-99 `Hold Esc 1.2 s` while keyboard capture is active.
struct PlayEscapeHoldTracker: Equatable, Sendable {
    static let holdSeconds: TimeInterval = 1.2

    enum DownOutcome: Equatable, Sendable {
        case armTimer
        case consumeRepeat
    }

    enum UpOutcome: Equatable, Sendable {
        case emitSyntheticTap(modifiers: HidModifierMask)
        case consumeAfterHold
        case passUnchanged
    }

    private(set) var isHolding = false
    private(set) var holdFired = false
    private var heldModifiers: HidModifierMask = []

    mutating func handleEscapeDown(isRepeat: Bool, modifiers: HidModifierMask) -> DownOutcome {
        if isHolding || isRepeat {
            return .consumeRepeat
        }
        isHolding = true
        holdFired = false
        heldModifiers = modifiers
        return .armTimer
    }

    mutating func handleTimerFired() -> Bool {
        guard isHolding, !holdFired else { return false }
        holdFired = true
        return true
    }

    mutating func handleEscapeUp() -> UpOutcome {
        guard isHolding else { return .passUnchanged }
        let fired = holdFired
        let mods = heldModifiers
        reset()
        return fired ? .consumeAfterHold : .emitSyntheticTap(modifiers: mods)
    }

    mutating func reset() {
        isHolding = false
        holdFired = false
        heldModifiers = []
    }
}

/// Centralized balanced cursor hide/unhide state machine preventing CoreGraphics
/// hide-refcount drift across Pointer Lock and Desktop Mode single cursor (M-05).
struct PlayCursorVisibilityState: Equatable, Sendable {
    private(set) var isHidden = false

    enum Transition: Equatable, Sendable {
        case none
        case hide
        case unhide
    }

    mutating func reconcile(
        pointerLockDisassociated: Bool,
        sessionMode: ScreenSessionMode,
        cursorInsideSurface: Bool,
        overlayVisible: Bool,
        hasBlockingModalOrPopover: Bool,
        isKeyWindow: Bool,
        remoteCursorVisible: Bool
    ) -> Transition {
        let hideForDesktopRemote = sessionMode == .desktop
            && cursorInsideSurface
            && !overlayVisible
            && !hasBlockingModalOrPopover
            && isKeyWindow
            && remoteCursorVisible
        let shouldHide = pointerLockDisassociated || hideForDesktopRemote
        guard isHidden != shouldHide else { return .none }
        isHidden = shouldHide
        return shouldHide ? .hide : .unhide
    }
}
