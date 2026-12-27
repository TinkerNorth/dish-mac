// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import AppKit
import DishCore
import DishTokens
import SwiftUI

/// AppKit seam configuring the D-94/D-96/D-99 Play `NSWindow`: dark appearance, black
/// `pictureGround`, `480 × 270` content floor, clamped `DishPlayWindow` frame restore,
/// visibility/miniaturize wake reporting, Game Mode FPS pointer-lock (`CGAssociateMouseAndMouseCursorPosition`
/// strictly while key), Desktop Mode full keyboard forwarding (`keyDown`/`keyUp`/`flagsChanged`),
/// and exact D-96 `Escape` / `Option+Cmd+O` / `Control+Option+Shift+G` routing.
struct PlayWindowHost: NSViewRepresentable {
    static let autosaveName = "DishPlayWindow"

    let controller: PlayWindowController
    let windowTitle: String
    var sessionMode: ScreenSessionMode = .game
    var pointerLocked = false
    let onUserClosed: @MainActor () -> Void
    let onVisibilityChanged: @MainActor (Bool, Bool) -> Void
    var onKey: @MainActor (UInt16, Bool, HidModifierMask, Bool) -> Void = { _, _, _, _ in }
    var onReleaseKeys: @MainActor () -> Void = {}
    var onPointerLockChanged: @MainActor (Bool) -> Void = { _ in }

    func makeNSView(context _: Context) -> PlayWindowAnchorView {
        PlayWindowAnchorView(
            controller: controller,
            onUserClosed: onUserClosed,
            onVisibilityChanged: onVisibilityChanged,
            onKey: onKey,
            onReleaseKeys: onReleaseKeys,
            onPointerLockChanged: onPointerLockChanged
        )
    }

    func updateNSView(_ nsView: PlayWindowAnchorView, context _: Context) {
        nsView.configureWindowIfNeeded(title: windowTitle)
        nsView.updateInputMode(
            sessionMode: sessionMode,
            pointerLocked: pointerLocked,
            onKey: onKey,
            onReleaseKeys: onReleaseKeys,
            onPointerLockChanged: onPointerLockChanged
        )
    }
}

@MainActor
final class PlayWindowAnchorView: NSView {
    private let controller: PlayWindowController
    private let onUserClosed: @MainActor () -> Void
    private let onVisibilityChanged: @MainActor (Bool, Bool) -> Void
    private var onKey: @MainActor (UInt16, Bool, HidModifierMask, Bool) -> Void
    private var onReleaseKeys: @MainActor () -> Void
    private var onPointerLockChanged: @MainActor (Bool) -> Void
    private var sessionMode: ScreenSessionMode = .game
    private var pointerLocked = false
    private var mouseDisassociated = false
    private var lastModifierFlags: NSEvent.ModifierFlags = []
    private weak var configuredWindow: NSWindow?
    private var windowObservers: [NSObjectProtocol] = []
    private var eventMonitor: Any?

    init(
        controller: PlayWindowController,
        onUserClosed: @escaping @MainActor () -> Void,
        onVisibilityChanged: @escaping @MainActor (Bool, Bool) -> Void,
        onKey: @escaping @MainActor (UInt16, Bool, HidModifierMask, Bool) -> Void,
        onReleaseKeys: @escaping @MainActor () -> Void,
        onPointerLockChanged: @escaping @MainActor (Bool) -> Void
    ) {
        self.controller = controller
        self.onUserClosed = onUserClosed
        self.onVisibilityChanged = onVisibilityChanged
        self.onKey = onKey
        self.onReleaseKeys = onReleaseKeys
        self.onPointerLockChanged = onPointerLockChanged
        super.init(frame: .zero)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        nil
    }

    func updateInputMode(
        sessionMode: ScreenSessionMode,
        pointerLocked: Bool,
        onKey: @escaping @MainActor (UInt16, Bool, HidModifierMask, Bool) -> Void,
        onReleaseKeys: @escaping @MainActor () -> Void,
        onPointerLockChanged: @escaping @MainActor (Bool) -> Void
    ) {
        self.sessionMode = sessionMode
        self.pointerLocked = pointerLocked
        self.onKey = onKey
        self.onReleaseKeys = onReleaseKeys
        self.onPointerLockChanged = onPointerLockChanged
        reconcilePointerLock()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil {
            releasePointerLockAndKeys()
            tearDownObserversAndMonitor()
        } else {
            configureWindowIfNeeded(title: window?.title ?? "")
        }
    }

    func configureWindowIfNeeded(title: String) {
        guard let window else { return }
        if !title.isEmpty, window.title != title {
            window.title = title
        }
        guard configuredWindow !== window else { return }
        configuredWindow = window
        controller.window = window
        controller.noteKeyWindowChanged(window.isKeyWindow)

        window.appearance = NSAppearance(named: .darkAqua)
        window.backgroundColor = NSColor(DishTheme.pictureGround)
        window.collectionBehavior.insert(.fullScreenPrimary)
        let minContentSize = NSSize(width: DishSize.playWindowMinWidth, height: DishSize.playWindowMinHeight)
        window.contentMinSize = minContentSize
        configureInitialFrame(for: window, minContentSize: minContentSize)

        installWindowObservers(for: window)
        installEventMonitor(for: window)
        onVisibilityChanged(true, window.isMiniaturized)
    }

    private func configureInitialFrame(for window: NSWindow, minContentSize: NSSize) {
        guard window.frameAutosaveName != PlayWindowHost.autosaveName else { return }
        let restored = window.setFrameUsingName(PlayWindowHost.autosaveName)
        window.setFrameAutosaveName(PlayWindowHost.autosaveName)
        let screen = window.screen ?? NSScreen.main ?? NSScreen.screens.first
        guard let visible = screen?.visibleFrame else { return }
        if !restored {
            let contentSize = playWindowDefaultSize(availableFrame: visible)
            let rawFrameSize = window.frameRect(forContentRect: CGRect(origin: .zero, size: contentSize)).size
            let frameSize = CGSize(
                width: min(rawFrameSize.width, visible.width),
                height: min(rawFrameSize.height, visible.height)
            )
            let origin = CGPoint(
                x: visible.midX - frameSize.width / 2,
                y: visible.midY - frameSize.height / 2
            )
            window.setFrame(CGRect(origin: origin, size: frameSize), display: false)
        } else {
            let minFrameSize = window.frameRect(forContentRect: CGRect(origin: .zero, size: minContentSize)).size
            let clamped = clampedWindowFrame(window.frame, minSize: minFrameSize, visibleFrame: visible)
            if clamped != window.frame {
                window.setFrame(clamped, display: false)
            }
        }
    }

    private func installWindowObservers(for window: NSWindow) {
        tearDownWindowObservers()
        observeWindowNotification(NSWindow.willCloseNotification, object: window) { view in
            view.releasePointerLockAndKeys()
            view.controller.cancelAutoHide()
            view.controller.dismissOverlay()
            view.controller.noteKeyWindowChanged(false)
            view.onVisibilityChanged(false, false)
            let programmatic = view.controller.isProgrammaticClose
            view.tearDownObserversAndMonitor()
            if !programmatic {
                view.onUserClosed()
            }
        }
        observeWindowNotification(NSWindow.didMiniaturizeNotification, object: window) {
            $0.releasePointerLockAndKeys()
            $0.onVisibilityChanged(false, true)
        }
        observeWindowNotification(NSWindow.didDeminiaturizeNotification, object: window) { $0.onVisibilityChanged(true, false) }
        observeWindowNotification(NSWindow.didEnterFullScreenNotification, object: window) { $0.controller.noteFullScreenChanged(true) }
        observeWindowNotification(NSWindow.didExitFullScreenNotification, object: window) { $0.controller.noteFullScreenChanged(false) }
        observeWindowNotification(NSWindow.didBecomeKeyNotification, object: window) {
            $0.controller.noteKeyWindowChanged(true)
            $0.reconcilePointerLock()
        }
        observeWindowNotification(NSWindow.didResignKeyNotification, object: window) {
            $0.controller.noteKeyWindowChanged(false)
            $0.releasePointerLockAndKeys()
        }
        observeWindowNotification(NSMenu.didBeginTrackingNotification, object: nil) { view in
            if view.configuredWindow?.isKeyWindow == true || view.controller.isHoveringOverlay {
                view.controller.setMenuOpen(true)
            }
        }
        observeWindowNotification(NSMenu.didEndTrackingNotification, object: nil) { view in
            view.controller.setMenuOpen(false)
        }
    }

    private func observeWindowNotification(
        _ name: Notification.Name,
        object: Any?,
        action: @escaping @MainActor (PlayWindowAnchorView) -> Void
    ) {
        let token = NotificationCenter.default.addObserver(forName: name, object: object, queue: nil) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                action(self)
            }
        }
        windowObservers.append(token)
    }

    private func installEventMonitor(for targetWindow: NSWindow) {
        tearDownMonitor()
        eventMonitor = NSEvent.addLocalMonitorForEvents(matching: [
            .mouseMoved,
            .keyDown,
            .keyUp,
            .flagsChanged
        ]) { [weak self, weak targetWindow] event in
            guard let self, let targetWindow, event.window === targetWindow else {
                return event
            }
            return handleLocalEvent(event, in: targetWindow)
        }
    }

    private var routesKeyboardToPc: Bool {
        !controller.overlayVisible
            && !controller.isCloseDialogOpen
            && !controller.isForceCloseDialogOpen
            && (sessionMode == .desktop || pointerLocked)
    }

    private func handleLocalEvent(_ event: NSEvent, in targetWindow: NSWindow) -> NSEvent? {
        switch event.type {
        case .mouseMoved:
            controller.handleMouseMoved()
            return event
        case .keyDown:
            return handleKeyDown(event, in: targetWindow)
        case .keyUp:
            if routesKeyboardToPc {
                onKey(event.keyCode, false, Self.hidModifiers(from: event.modifierFlags), false)
                return nil
            }
            return event
        case .flagsChanged:
            if routesKeyboardToPc {
                handleFlagsChanged(event)
                return nil
            }
            lastModifierFlags = event.modifierFlags
            return event
        default:
            return event
        }
    }

    private func handleKeyDown(_ event: NSEvent, in targetWindow: NSWindow) -> NSEvent? {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        // Option+Cmd+O: always summon/toggle Command Overlay & release capture cleanly
        if event.keyCode == 31, flags == [.option, .command] {
            if pointerLocked {
                setPointerLockActive(false)
                onPointerLockChanged(false)
            }
            onReleaseKeys()
            controller.toggleOverlay()
            return nil
        }
        // Control+Option+Shift+G: toggle FPS pointer lock in Game Mode
        if event.keyCode == 5, flags == [.control, .option, .shift], sessionMode == .game {
            let next = !pointerLocked
            pointerLocked = next
            reconcilePointerLock()
            onPointerLockChanged(next)
            return nil
        }
        if routesKeyboardToPc {
            onKey(event.keyCode, true, Self.hidModifiers(from: event.modifierFlags), event.isARepeat)
            return nil
        }
        if event.keyCode == 48 { // Tab summons the on-demand command overlay when not forwarding keys
            controller.summonOverlay()
            return event
        }
        if event.keyCode == 53 { // Exact D-96 Escape precedence
            switch controller.handleEscapeKey() {
            case .passToDialog:
                return event
            case .dismissedOverlay, .summonedOverlay:
                return nil
            case .exitFullScreen:
                targetWindow.toggleFullScreen(nil)
                return nil
            }
        }
        return event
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
        default: current.rawValue > lastModifierFlags.rawValue
        }
        lastModifierFlags = current
        onKey(event.keyCode, pressed, hidMods, false)
    }

    private func reconcilePointerLock() {
        let shouldLock = pointerLocked
            && sessionMode == .game
            && !controller.overlayVisible
            && (configuredWindow?.isKeyWindow == true)
        setPointerLockActive(shouldLock)
    }

    private func setPointerLockActive(_ active: Bool) {
        guard mouseDisassociated != active else { return }
        mouseDisassociated = active
        CGAssociateMouseAndMouseCursorPosition(active ? 0 : 1)
        if active {
            NSCursor.hide()
        } else {
            NSCursor.unhide()
        }
    }

    private func releasePointerLockAndKeys() {
        onReleaseKeys()
        if mouseDisassociated {
            setPointerLockActive(false)
        }
        if pointerLocked {
            pointerLocked = false
            onPointerLockChanged(false)
        }
    }
}

private extension PlayWindowAnchorView {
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

    func tearDownObserversAndMonitor() {
        tearDownWindowObservers()
        tearDownMonitor()
    }

    func tearDownWindowObservers() {
        for token in windowObservers {
            NotificationCenter.default.removeObserver(token)
        }
        windowObservers.removeAll()
    }

    func tearDownMonitor() {
        if let monitor = eventMonitor {
            NSEvent.removeMonitor(monitor)
            eventMonitor = nil
        }
        controller.cancelAutoHide()
    }
}
