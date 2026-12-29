// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import AppKit
import DishCore
import Foundation

extension PlayWindowAnchorView {

    var routesKeyboardToPc: Bool {
        !controller.overlayVisible
            && !controller.isCloseDialogOpen
            && !controller.isForceCloseDialogOpen
            && (input.sessionMode == .desktop || input.pointerLocked)
    }

    func handleLocalEvent(_ event: NSEvent, in targetWindow: NSWindow) -> NSEvent? {
        switch event.type {
        case .mouseMoved:
            controller.handleMouseMoved()
            reconcileCursorVisibility()
            return event
        case .keyDown:
            return handleKeyDown(event, in: targetWindow)
        case .keyUp:
            return handleKeyUp(event)
        case .flagsChanged:
            return handleFlagsEvent(event)
        default:
            return event
        }
    }

    private func handleFlagsEvent(_ event: NSEvent) -> NSEvent? {
        if input.keyboardGate.shouldSuppressFlagsChanged(flags: event.modifierFlags) {
            input.lastModifierFlags = event.modifierFlags
            return nil
        }
        if routesKeyboardToPc {
            handleFlagsChanged(event)
            return nil
        }
        input.lastModifierFlags = event.modifierFlags
        return event
    }

    private func handleKeyDown(_ event: NSEvent, in targetWindow: NSWindow) -> NSEvent? {
        let decision = input.keyboardGate.evaluateKeyDown(
            keyCode: event.keyCode,
            flags: event.modifierFlags,
            sessionMode: input.sessionMode,
            routesKeyboardToPc: routesKeyboardToPc,
            swapCommandControl: input.swapCommandControl
        )
        return applyKeyDownDecision(decision, event: event, targetWindow: targetWindow)
    }

    private func applyKeyDownDecision(
        _ decision: PlayKeyboardDecision,
        event: NSEvent,
        targetWindow: NSWindow
    ) -> NSEvent? {
        switch decision {
        case .passToAppKitAfterReleaseKeys:
            releasePointerLockAndKeys()
            return event
        case .toggleOverlay:
            toggleOverlayFromShortcut()
            return nil
        case .togglePointerLock:
            togglePointerLockFromShortcut()
            return nil
        case .handleEscapeWhileCapturing:
            handleEscapeKeyDownWhileCapturing(event)
            return nil
        case .forwardKey:
            input.onKey(event.keyCode, true, Self.hidModifiers(from: event.modifierFlags), event.isARepeat)
            return nil
        case .consumeSuppressed:
            return nil
        case .summonOverlayAndPass:
            controller.summonOverlay()
            reconcileCursorVisibility()
            return event
        case .handleEscapeNoCapture:
            return handleEscapeNoCapture(event, targetWindow: targetWindow)
        case .passUnchanged:
            return event
        }
    }

    private func toggleOverlayFromShortcut() {
        cancelEscapeHold()
        if input.pointerLocked {
            setPointerLockActive(false)
            input.onPointerLockChanged(false)
        }
        input.onReleaseKeys()
        controller.toggleOverlay()
        reconcileCursorVisibility()
    }

    private func togglePointerLockFromShortcut() {
        cancelEscapeHold()
        let next = !input.pointerLocked
        input.pointerLocked = next
        reconcilePointerLock()
        input.onPointerLockChanged(next)
    }

    private func handleEscapeNoCapture(_ event: NSEvent, targetWindow: NSWindow) -> NSEvent? {
        switch controller.handleEscapeKey() {
        case .passToDialog:
            return event
        case .dismissedPopover, .dismissedOverlay, .summonedOverlay:
            reconcileCursorVisibility()
            return nil
        case .exitFullScreen:
            targetWindow.toggleFullScreen(nil)
            return nil
        }
    }

    private func handleKeyUp(_ event: NSEvent) -> NSEvent? {
        if event.keyCode == 53, input.escapeHold.isHolding {
            input.escapeHoldTimer?.invalidate()
            input.escapeHoldTimer = nil
            switch input.escapeHold.handleEscapeUp() {
            case let .emitSyntheticTap(mods):
                if routesKeyboardToPc {
                    input.onKey(53, true, mods, false)
                    input.onKey(53, false, mods, false)
                }
                return nil
            case .consumeAfterHold:
                return nil
            case .passUnchanged:
                break
            }
        }
        switch input.keyboardGate.evaluateKeyUp(keyCode: event.keyCode, routesKeyboardToPc: routesKeyboardToPc) {
        case .consumeSuppressed:
            return nil
        case .forwardKey:
            input.onKey(event.keyCode, false, Self.hidModifiers(from: event.modifierFlags), false)
            return nil
        default:
            return event
        }
    }

    private func handleEscapeKeyDownWhileCapturing(_ event: NSEvent) {
        let mods = Self.hidModifiers(from: event.modifierFlags)
        guard input.escapeHold.handleEscapeDown(isRepeat: event.isARepeat, modifiers: mods) == .armTimer else {
            return
        }
        input.escapeHoldTimer?.invalidate()
        input.escapeHoldTimer = Self.makeEscapeHoldTimer(delay: PlayEscapeHoldTracker.holdSeconds) { [weak self] in
            Task { @MainActor [weak self] in
                self?.handleEscapeHoldFired()
            }
        }
    }

    private func handleEscapeHoldFired() {
        input.escapeHoldTimer = nil
        guard input.escapeHold.handleTimerFired() else { return }
        input.keyboardGate.suppressKeyUp(for: 53)
        if input.pointerLocked {
            setPointerLockActive(false)
            input.onPointerLockChanged(false)
        }
        input.onReleaseKeys()
        controller.summonOverlay()
        reconcileCursorVisibility()
    }

    func cancelEscapeHold() {
        input.escapeHoldTimer?.invalidate()
        input.escapeHoldTimer = nil
        input.escapeHold.reset()
    }

    private func handleFlagsChanged(_ event: NSEvent) {
        let current = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        let hidMods = Self.hidModifiers(from: current)
        let pressed: Bool = switch event.keyCode {
        case 56, 60: current.contains(.shift)
        case 59, 62: current.contains(.control)
        case 58, 61: current.contains(.option)
        case 55, 54: current.contains(.command)
        case 57: current.contains(.capsLock)
        default: current.rawValue > input.lastModifierFlags.rawValue
        }
        input.lastModifierFlags = current
        input.onKey(event.keyCode, pressed, hidMods, false)
    }

    func reconcilePointerLock() {
        let shouldLock = input.pointerLocked
            && input.sessionMode == .game
            && !controller.overlayVisible
            && (configuredWindow?.isKeyWindow == true)
        setPointerLockActive(shouldLock)
    }

    func setPointerLockActive(_ active: Bool) {
        guard input.mouseDisassociated != active else { return }
        input.mouseDisassociated = active
        CGAssociateMouseAndMouseCursorPosition(active ? 0 : 1)
        reconcileCursorVisibility()
    }

    /// Single authoritative `NSCursor.hide()`/`unhide()` guard preventing refcount drift (M-05).
    func reconcileCursorVisibility() {
        let transition = input.cursorState.reconcile(
            pointerLockDisassociated: input.mouseDisassociated,
            sessionMode: input.sessionMode,
            cursorInsideSurface: input.cursorInsideSurface,
            overlayVisible: controller.overlayVisible,
            hasBlockingModalOrPopover: controller.hasBlockingModalOrPopover,
            isKeyWindow: configuredWindow?.isKeyWindow == true,
            remoteCursorVisible: mailbox.isRemoteCursorVisible
        )
        switch transition {
        case .none: break
        case .hide: NSCursor.hide()
        case .unhide: NSCursor.unhide()
        }
    }

    func syncTopSafeAreaInset(for window: NSWindow?) {
        let inset: CGFloat = if controller.isFullScreen, let screen = window?.screen {
            screen.safeAreaInsets.top
        } else {
            0
        }
        controller.updateTopSafeAreaInset(inset)
    }

    func releasePointerLockAndKeys() {
        cancelEscapeHold()
        input.keyboardGate.reset()
        input.onReleaseKeys()
        if input.mouseDisassociated {
            setPointerLockActive(false)
        }
        if input.pointerLocked {
            input.pointerLocked = false
            input.onPointerLockChanged(false)
        }
        reconcileCursorVisibility()
    }

    private nonisolated static func makeEscapeHoldTimer(
        delay: TimeInterval,
        handler: @escaping @Sendable () -> Void
    ) -> Timer {
        Timer.scheduledTimer(withTimeInterval: delay, repeats: false) { _ in
            handler()
        }
    }

    static func hidModifiers(from flags: NSEvent.ModifierFlags) -> HidModifierMask {
        var mask: HidModifierMask = []
        if flags.contains(.control) {
            mask.insert(.leftControl)
        }
        if flags.contains(.shift) {
            mask.insert(.leftShift)
        }
        if flags.contains(.option) {
            mask.insert(.leftAlt)
        }
        if flags.contains(.command) {
            mask.insert(.leftMeta)
        }
        return mask
    }
}
