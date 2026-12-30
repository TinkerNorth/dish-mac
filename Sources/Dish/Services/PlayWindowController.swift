// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import AppKit
import DishCore
import DishEngine
import DishKernel
import Observation
import SwiftUI

/// Outcome of handling the keyboard `Escape` key in the D-96 Play window.
/// macOS Tier 1 (`ERR-UX-09`, `DIV-MAC-06`): strictly keyboard-driven (never Gamepad `B`).
typealias PlayEscapeAction = PlayOverlayEscapeOutcome

/// Every non-sheet popover anchored to the Play Command Overlay (backed by pure `PlayOverlaySubmenu`).
typealias PlayOverlayPopoverKind = PlayOverlaySubmenu

/// Thin AppKit window & cursor host delegating all `PlayOverlayStack` LIFO state and
/// 4 s idle auto-hide scheduling to the protocol-agnostic `PlayOverlayController`.
@MainActor
@Observable
final class PlayWindowController {

    private(set) var isKeyWindow = false
    /// Top safe-area inset in fullscreen on notched MacBooks so top HUD/bars clear the camera housing (M-11).
    private(set) var topSafeAreaInset: CGFloat = 0
    var requestCloseAppSheet = false
    var requestForceCloseAppSheet = false
    var requestToggleVirtualKeyboard = false

    let overlay: PlayOverlayController
    /// The app's ticker: the overlay's auto-hide and the window's Escape hold run on it.
    let ticker: any MainActorTicker
    @ObservationIgnored weak var window: NSWindow?
    @ObservationIgnored var isProgrammaticClose = false
    @ObservationIgnored private var isCursorHidden = false

    static let autoHideDelay: TimeInterval = PlayOverlayController.defaultAutoHideDelay

    init(ticker: any MainActorTicker) {
        self.ticker = ticker
        overlay = PlayOverlayController(ticker: ticker, isVoiceOverActive: { NSWorkspace.shared.isVoiceOverEnabled })
        overlay.onShowCursorRequested = { [weak self] in
            self?.showCursorIfHidden()
        }
        overlay.onAutoHideCursorRequested = { [weak self] in
            self?.hideCursor()
        }
    }

    var onInteractionBlockedChanged: ((Bool) -> Void)? {
        get { overlay.onInteractionBlockedChanged }
        set { overlay.onInteractionBlockedChanged = newValue }
    }

    var isFullScreen: Bool {
        overlay.isFullScreen
    }

    var overlayStack: PlayOverlayStack {
        overlay.overlayStack
    }

    /// D-96: zero persistent chrome at rest — hidden until explicitly summoned.
    var overlayVisible: Bool {
        overlay.overlayVisible
    }

    var activePopover: PlayOverlayPopoverKind? {
        overlay.activeSubmenu
    }

    var isHoveringOverlay: Bool {
        overlay.isHoveringOverlay
    }

    var isCloseDialogOpen: Bool {
        get { overlay.isCloseDialogOpen }
        set {
            if newValue {
                overlay.openConfirmation(.closeApp(appId: "", appName: "", viewerCount: 1))
            } else if overlay.isCloseDialogOpen {
                overlay.dismissConfirmation()
            }
        }
    }

    var isForceCloseDialogOpen: Bool {
        get { overlay.isForceCloseDialogOpen }
        set {
            if newValue {
                overlay.openConfirmation(.forceCloseApp(appId: "", appName: ""))
            } else if overlay.isForceCloseDialogOpen {
                overlay.dismissConfirmation()
            }
        }
    }

    /// Internal test seam verifying `.mouseMoved` coalesces into a single scheduled handle.
    var activeHideTimerIdentity: ObjectIdentifier? {
        overlay.activeAutoHideHandleIdentity
    }

    var hasBlockingModalOrPopover: Bool {
        overlay.hasBlockingModalOrPopover
    }

    var shouldPauseAutoHide: Bool {
        overlay.shouldPauseAutoHide
    }

    func setHoveringOverlay(_ hovering: Bool) {
        overlay.setHoveringOverlay(hovering)
    }

    func setKeyboardFocused(_ focused: Bool) {
        overlay.setKeyboardFocused(focused)
    }

    func setAutoHideHold(_ hold: PlayOverlayAutoHideHold, active: Bool) {
        overlay.setAutoHideHold(hold, active: active)
    }

    func popoverBinding(for kind: PlayOverlayPopoverKind) -> Binding<Bool> {
        Binding(
            get: { self.overlay.activeSubmenu == kind },
            set: { [weak self] presented in
                self?.overlay.setSubmenuOpen(kind, open: presented)
            }
        )
    }

    func togglePopover(_ kind: PlayOverlayPopoverKind) {
        overlay.toggleSubmenu(kind)
    }

    func setPopoverOpen(_ kind: PlayOverlayPopoverKind, open: Bool) {
        overlay.setSubmenuOpen(kind, open: open)
    }

    func setMenuOpen(_ open: Bool) {
        overlay.setAutoHideHold(.appKitMenu, active: open)
    }

    func updateTopSafeAreaInset(_ inset: CGFloat) {
        let clamped = max(0, inset)
        guard abs(topSafeAreaInset - clamped) > 0.5 else { return }
        topSafeAreaInset = clamped
    }

    func noteKeyWindowChanged(_ key: Bool) {
        guard isKeyWindow != key else { return }
        isKeyWindow = key
    }

    func summonOverlay() {
        overlay.summonOverlay()
    }

    func dismissOverlay() {
        overlay.dismissOverlay()
    }

    func toggleOverlay() {
        overlay.toggleOverlay()
    }

    func handleMouseMoved() {
        overlay.handlePointerActivity()
    }

    @discardableResult
    func handleEscapeKey(hasOpenAppKitMenu: Bool = false) -> PlayEscapeAction {
        overlay.handleEscapeKey(hasOpenAppKitMenu: hasOpenAppKitMenu)
    }

    func toggleFullScreen() {
        window?.toggleFullScreen(nil)
    }

    func raiseWindow() {
        window?.makeKeyAndOrderFront(nil)
        NSApplication.shared.activate(ignoringOtherApps: true)
    }

    func programmaticallyClose() {
        guard let window else { return }
        isProgrammaticClose = true
        if isFullScreen {
            window.toggleFullScreen(nil)
        }
        window.close()
        isProgrammaticClose = false
    }

    func requestCloseCurrentApp() {
        requestCloseAppSheet = true
        summonOverlay()
    }

    func requestForceCloseCurrentApp() {
        requestForceCloseAppSheet = true
        summonOverlay()
    }

    func summonAndOpenPopover(_ kind: PlayOverlayPopoverKind) {
        overlay.summonAndOpenSubmenu(kind)
    }

    func requestToggleVirtualKeyboardPopover() {
        overlay.toggleVirtualKeyboardSubmenu()
    }

    func noteFullScreenChanged(_ fullScreen: Bool) {
        overlay.noteFullScreenChanged(fullScreen)
    }

    func cancelAutoHide() {
        overlay.cancelAutoHide()
    }

    private func showCursorIfHidden() {
        if isCursorHidden {
            NSCursor.setHiddenUntilMouseMoves(false)
            isCursorHidden = false
        }
    }

    private func hideCursor() {
        NSCursor.setHiddenUntilMouseMoves(true)
        isCursorHidden = true
    }
}
