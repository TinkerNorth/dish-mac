// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import AppKit
import DishTokens
import SwiftUI

/// AppKit seam configuring the D-94/D-96 Play `NSWindow`: dark appearance, black
/// `pictureGround`, `480 × 270` content floor, clamped `DishPlayWindow` frame restore,
/// visibility/miniaturize wake reporting, passive cursor-only mouseMoved handling,
/// and exact D-96 `Escape` / `Tab` routing.
struct PlayWindowHost: NSViewRepresentable {
    static let autosaveName = "DishPlayWindow"

    let controller: PlayWindowController
    let windowTitle: String
    let onUserClosed: @MainActor () -> Void
    let onVisibilityChanged: @MainActor (Bool, Bool) -> Void

    func makeNSView(context _: Context) -> PlayWindowAnchorView {
        PlayWindowAnchorView(
            controller: controller,
            onUserClosed: onUserClosed,
            onVisibilityChanged: onVisibilityChanged
        )
    }

    func updateNSView(_ nsView: PlayWindowAnchorView, context _: Context) {
        nsView.configureWindowIfNeeded(title: windowTitle)
    }
}

@MainActor
final class PlayWindowAnchorView: NSView {
    private let controller: PlayWindowController
    private let onUserClosed: @MainActor () -> Void
    private let onVisibilityChanged: @MainActor (Bool, Bool) -> Void
    private weak var configuredWindow: NSWindow?
    private var windowObservers: [NSObjectProtocol] = []
    private var eventMonitor: Any?

    init(
        controller: PlayWindowController,
        onUserClosed: @escaping @MainActor () -> Void,
        onVisibilityChanged: @escaping @MainActor (Bool, Bool) -> Void
    ) {
        self.controller = controller
        self.onUserClosed = onUserClosed
        self.onVisibilityChanged = onVisibilityChanged
        super.init(frame: .zero)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        nil
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil {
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

        // D-94/D-96: dark chrome, black letterbox ground, native fullscreen, 480 × 270 content min,
        // and ZERO persistent chrome at rest (do not summon overlay on open).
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
        observeWindowNotification(NSWindow.didMiniaturizeNotification, object: window) { $0.onVisibilityChanged(false, true) }
        observeWindowNotification(NSWindow.didDeminiaturizeNotification, object: window) { $0.onVisibilityChanged(true, false) }
        observeWindowNotification(NSWindow.didEnterFullScreenNotification, object: window) { $0.controller.noteFullScreenChanged(true) }
        observeWindowNotification(NSWindow.didExitFullScreenNotification, object: window) { $0.controller.noteFullScreenChanged(false) }
        observeWindowNotification(NSWindow.didBecomeKeyNotification, object: window) { $0.controller.noteKeyWindowChanged(true) }
        observeWindowNotification(NSWindow.didResignKeyNotification, object: window) { $0.controller.noteKeyWindowChanged(false) }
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
            .keyDown
        ]) { [weak self, weak targetWindow] event in
            guard let self, let targetWindow, event.window === targetWindow else {
                return event
            }
            return handleLocalEvent(event, in: targetWindow)
        }
    }

    private func handleLocalEvent(_ event: NSEvent, in targetWindow: NSWindow) -> NSEvent? {
        switch event.type {
        case .mouseMoved:
            // D-96: passive mouse movement NEVER summons the overlay.
            controller.handleMouseMoved()
            return event
        case .keyDown:
            if event.keyCode == 48 { // Tab summons the on-demand command overlay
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
        default:
            return event
        }
    }

    private func tearDownObserversAndMonitor() {
        tearDownWindowObservers()
        tearDownMonitor()
    }

    private func tearDownWindowObservers() {
        for token in windowObservers {
            NotificationCenter.default.removeObserver(token)
        }
        windowObservers.removeAll()
    }

    private func tearDownMonitor() {
        if let monitor = eventMonitor {
            NSEvent.removeMonitor(monitor)
            eventMonitor = nil
        }
        controller.cancelAutoHide()
    }
}
