// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import AppKit
import DishCore
import DishEngine
import DishKernel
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
    let mailbox: ScreenFrameMailbox
    let windowTitle: String
    var sessionMode: ScreenSessionMode = .game
    var pointerLocked = false
    var swapCommandControl = false
    var cursorInsideSurface = false
    let onUserClosed: @MainActor () -> Void
    let onVisibilityChanged: @MainActor (Bool, Bool) -> Void
    var onOcclusionChanged: @MainActor (Bool) -> Void = { _ in }
    var onKey: @MainActor (UInt16, Bool, HidModifierMask, Bool) -> Void = { _, _, _, _ in }
    var onReleaseKeys: @MainActor () -> Void = {}
    var onPointerLockChanged: @MainActor (Bool) -> Void = { _ in }

    func makeNSView(context _: Context) -> PlayWindowAnchorView {
        PlayWindowAnchorView(
            controller: controller,
            mailbox: mailbox,
            onUserClosed: onUserClosed,
            onVisibilityChanged: onVisibilityChanged,
            onOcclusionChanged: onOcclusionChanged,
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
            swapCommandControl: swapCommandControl,
            cursorInsideSurface: cursorInsideSurface,
            onOcclusionChanged: onOcclusionChanged,
            onKey: onKey,
            onReleaseKeys: onReleaseKeys,
            onPointerLockChanged: onPointerLockChanged
        )
    }
}

/// Grouped Play-window keyboard, cursor, and pointer-lock state owned by `PlayWindowAnchorView`.
@MainActor
struct PlayWindowInputState {
    var onOcclusionChanged: @MainActor (Bool) -> Void = { _ in }
    var onKey: @MainActor (UInt16, Bool, HidModifierMask, Bool) -> Void = { _, _, _, _ in }
    var onReleaseKeys: @MainActor () -> Void = {}
    var onPointerLockChanged: @MainActor (Bool) -> Void = { _ in }
    var sessionMode: ScreenSessionMode = .game
    var pointerLocked = false
    var swapCommandControl = false
    var cursorInsideSurface = false
    var mouseDisassociated = false
    var cursorState = PlayCursorVisibilityState()
    var keyboardGate = PlayKeyboardGate()
    var escapeHold = PlayEscapeHoldTracker()
    var escapeHoldTimer: (any TickerHandle)?
    var lastModifierFlags: NSEvent.ModifierFlags = []
}

@MainActor
final class PlayWindowAnchorView: NSView {
    let controller: PlayWindowController
    let mailbox: ScreenFrameMailbox
    private let onUserClosed: @MainActor () -> Void
    private let onVisibilityChanged: @MainActor (Bool, Bool) -> Void
    var input: PlayWindowInputState
    weak var configuredWindow: NSWindow?
    private var windowObservers: [NSObjectProtocol] = []
    private var eventMonitor: Any?

    init(
        controller: PlayWindowController,
        mailbox: ScreenFrameMailbox,
        onUserClosed: @escaping @MainActor () -> Void,
        onVisibilityChanged: @escaping @MainActor (Bool, Bool) -> Void,
        onOcclusionChanged: @escaping @MainActor (Bool) -> Void = { _ in },
        onKey: @escaping @MainActor (UInt16, Bool, HidModifierMask, Bool) -> Void,
        onReleaseKeys: @escaping @MainActor () -> Void,
        onPointerLockChanged: @escaping @MainActor (Bool) -> Void
    ) {
        self.controller = controller
        self.mailbox = mailbox
        self.onUserClosed = onUserClosed
        self.onVisibilityChanged = onVisibilityChanged
        input = PlayWindowInputState(
            onOcclusionChanged: onOcclusionChanged,
            onKey: onKey,
            onReleaseKeys: onReleaseKeys,
            onPointerLockChanged: onPointerLockChanged
        )
        super.init(frame: .zero)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        nil
    }

    func updateInputMode(
        sessionMode: ScreenSessionMode,
        pointerLocked: Bool,
        swapCommandControl: Bool,
        cursorInsideSurface: Bool,
        onOcclusionChanged: @escaping @MainActor (Bool) -> Void = { _ in },
        onKey: @escaping @MainActor (UInt16, Bool, HidModifierMask, Bool) -> Void,
        onReleaseKeys: @escaping @MainActor () -> Void,
        onPointerLockChanged: @escaping @MainActor (Bool) -> Void
    ) {
        input.sessionMode = sessionMode
        input.pointerLocked = pointerLocked
        input.swapCommandControl = swapCommandControl
        input.cursorInsideSurface = cursorInsideSurface
        input.onOcclusionChanged = onOcclusionChanged
        input.onKey = onKey
        input.onReleaseKeys = onReleaseKeys
        input.onPointerLockChanged = onPointerLockChanged
        reconcilePointerLock()
        reconcileCursorVisibility()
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
        window.identifier = DishWindowIdentifier.play
        controller.window = window
        controller.noteKeyWindowChanged(window.isKeyWindow)
        syncTopSafeAreaInset(for: window)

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
        installWindowLifecycleObservers(for: window)
        installWindowFocusAndMenuObservers(for: window)
    }

    private func installWindowLifecycleObservers(for window: NSWindow) {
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
        observeWindowNotification(NSWindow.didEnterFullScreenNotification, object: window) {
            $0.controller.noteFullScreenChanged(true)
            $0.syncTopSafeAreaInset(for: $0.configuredWindow)
        }
        observeWindowNotification(NSWindow.didExitFullScreenNotification, object: window) {
            $0.controller.noteFullScreenChanged(false)
            $0.syncTopSafeAreaInset(for: $0.configuredWindow)
        }
        observeWindowNotification(NSWindow.didChangeScreenNotification, object: window) {
            $0.syncTopSafeAreaInset(for: $0.configuredWindow)
        }
        observeWindowNotification(NSWindow.didChangeOcclusionStateNotification, object: window) { view in
            guard let win = view.configuredWindow else { return }
            view.input.onOcclusionChanged(!win.occlusionState.contains(.visible))
        }
    }

    private func installWindowFocusAndMenuObservers(for window: NSWindow) {
        observeWindowNotification(NSWindow.didBecomeKeyNotification, object: window) {
            $0.controller.noteKeyWindowChanged(true)
            $0.reconcilePointerLock()
            $0.reconcileCursorVisibility()
        }
        observeWindowNotification(NSWindow.didResignKeyNotification, object: window) {
            $0.controller.noteKeyWindowChanged(false)
            $0.releasePointerLockAndKeys()
        }
        observeWindowNotification(NSMenu.didBeginTrackingNotification, object: nil) { view in
            if view.configuredWindow?.isKeyWindow == true || view.controller.isHoveringOverlay {
                view.controller.setMenuOpen(true)
                view.reconcileCursorVisibility()
            }
        }
        observeWindowNotification(NSMenu.didEndTrackingNotification, object: nil) { view in
            view.controller.setMenuOpen(false)
            view.reconcileCursorVisibility()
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
}

private extension PlayWindowAnchorView {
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
