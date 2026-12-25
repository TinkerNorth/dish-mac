// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import AppKit
import DishTokens
import Observation
import SwiftUI

/// Default D-94 Play window size: `1280 × 720`, clamped to 85% of the available
/// screen work area while preserving 16:9 aspect ratio, never below `480 × 270`.
func playWindowDefaultSize(availableFrame: CGRect?) -> CGSize {
    let minW = DishSize.playWindowMinWidth
    let minH = DishSize.playWindowMinHeight
    let baseW = DishSize.playWindowDefaultWidth
    let baseH = DishSize.playWindowDefaultHeight
    guard let frame = availableFrame, frame.width > 0, frame.height > 0 else {
        return CGSize(width: baseW, height: baseH)
    }
    let maxW = max(minW, frame.width * 0.85)
    let maxH = max(minH, frame.height * 0.85)
    let scale = min(1.0, min(maxW / baseW, maxH / baseH))
    let width = max(minW, (baseW * scale).rounded())
    let height = max(minH, (baseH * scale).rounded())
    return CGSize(width: width, height: height)
}

/// Active screen pixel resolution and refresh rate for Protocol 6 `viewer` negotiation.
@MainActor
func currentDisplayMetrics() -> (width: Int, height: Int, refreshHz: Int) {
    let screen = NSScreen.main ?? NSScreen.screens.first
    let scale = screen?.backingScaleFactor ?? 2.0
    let frame = screen?.frame ?? CGRect(x: 0, y: 0, width: 1920, height: 1080)
    let width = max(640, Int((frame.width * scale).rounded()))
    let height = max(360, Int((frame.height * scale).rounded()))
    let refreshHz = max(60, screen?.maximumFramesPerSecond ?? 60)
    return (width, height, refreshHz)
}

/// Coordinates the dedicated Play `NSWindow` lifecycle, native Space fullscreen,
/// 3 s pointer-stillness auto-hide, cursor hiding, and `Escape` fullscreen exit (D-94).
@MainActor
@Observable
final class PlayWindowController {

    private(set) var isFullScreen = false
    private(set) var pillVisible = true
    var isCloseDialogOpen = false
    var requestCloseAppSheet = false

    @ObservationIgnored weak var window: NSWindow?
    @ObservationIgnored var isProgrammaticClose = false
    @ObservationIgnored private var forceKeepVisible = false
    @ObservationIgnored private var isHoveringPill = false
    @ObservationIgnored private var isKeyboardFocused = false
    @ObservationIgnored private var hideTimer: Timer?

    private static let autoHideDelay: TimeInterval = 3.0

    var shouldKeepPillVisible: Bool {
        forceKeepVisible
            || isHoveringPill
            || isKeyboardFocused
            || isCloseDialogOpen
            || NSWorkspace.shared.isVoiceOverEnabled
    }

    func updateForceKeepVisible(_ keep: Bool) {
        guard forceKeepVisible != keep else { return }
        forceKeepVisible = keep
        reconcilePillVisibility()
    }

    func setHoveringPill(_ hovering: Bool) {
        guard isHoveringPill != hovering else { return }
        isHoveringPill = hovering
        reconcilePillVisibility()
    }

    func setKeyboardFocused(_ focused: Bool) {
        guard isKeyboardFocused != focused else { return }
        isKeyboardFocused = focused
        reconcilePillVisibility()
    }

    func revealPillAndScheduleHide() {
        pillVisible = true
        NSCursor.setHiddenUntilMouseMoves(false)
        scheduleHideIfAllowed()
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
        revealPillAndScheduleHide()
    }

    func noteFullScreenChanged(_ fullScreen: Bool) {
        isFullScreen = fullScreen
        if !fullScreen {
            NSCursor.setHiddenUntilMouseMoves(false)
        }
        reconcilePillVisibility()
    }

    func cancelAutoHide() {
        hideTimer?.invalidate()
        hideTimer = nil
        NSCursor.setHiddenUntilMouseMoves(false)
    }

    private func reconcilePillVisibility() {
        if shouldKeepPillVisible {
            hideTimer?.invalidate()
            hideTimer = nil
            pillVisible = true
            NSCursor.setHiddenUntilMouseMoves(false)
        } else {
            scheduleHideIfAllowed()
        }
    }

    private func scheduleHideIfAllowed() {
        hideTimer?.invalidate()
        hideTimer = nil
        guard !shouldKeepPillVisible else { return }
        hideTimer = Self.makeAutoHideTimer(delay: Self.autoHideDelay) { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, !shouldKeepPillVisible else { return }
                pillVisible = false
                if isFullScreen {
                    NSCursor.setHiddenUntilMouseMoves(true)
                }
            }
        }
    }

    /// Swift 6.3.3 CI-safe timer factory (`nonisolated static func` avoids capturing `@MainActor` isolation).
    private nonisolated static func makeAutoHideTimer(
        delay: TimeInterval,
        handler: @escaping @Sendable () -> Void
    ) -> Timer {
        Timer.scheduledTimer(withTimeInterval: delay, repeats: false) { _ in
            handler()
        }
    }
}

/// AppKit seam configuring the D-94 Play `NSWindow`: dark appearance, black
/// `pictureGround`, `480 × 270` floor, clamped `DishPlayWindow` frame restore,
/// visibility/miniaturize wake reporting, and `Escape` fullscreen-only handling.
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
    private var windowDelegate: PlayWindowDelegate?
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
            tearDownMonitor()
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

        // D-94: dark chrome, black letterbox ground, native fullscreen, 480 × 270 min.
        window.appearance = NSAppearance(named: .darkAqua)
        window.backgroundColor = NSColor(DishTheme.pictureGround)
        window.collectionBehavior.insert(.fullScreenPrimary)
        let minSize = NSSize(width: DishSize.playWindowMinWidth, height: DishSize.playWindowMinHeight)
        window.minSize = minSize

        if window.frameAutosaveName != PlayWindowHost.autosaveName {
            let restored = window.setFrameUsingName(PlayWindowHost.autosaveName)
            window.setFrameAutosaveName(PlayWindowHost.autosaveName)
            let screen = window.screen ?? NSScreen.main ?? NSScreen.screens.first
            if let visible = screen?.visibleFrame {
                if !restored {
                    let size = playWindowDefaultSize(availableFrame: visible)
                    let origin = CGPoint(
                        x: visible.midX - size.width / 2,
                        y: visible.midY - size.height / 2
                    )
                    window.setFrame(CGRect(origin: origin, size: size), display: false)
                } else {
                    let clamped = clampedWindowFrame(window.frame, minSize: minSize, visibleFrame: visible)
                    if clamped != window.frame {
                        window.setFrame(clamped, display: false)
                    }
                }
            }
        }

        let delegate = PlayWindowDelegate(
            controller: controller,
            onUserClosed: { [weak self] in
                self?.tearDownMonitor()
                self?.onUserClosed()
            },
            onVisibilityChanged: onVisibilityChanged
        )
        windowDelegate = delegate
        window.delegate = delegate
        installEventMonitor(for: window)
        onVisibilityChanged(true, window.isMiniaturized)
        controller.revealPillAndScheduleHide()
    }

    private func installEventMonitor(for targetWindow: NSWindow) {
        tearDownMonitor()
        eventMonitor = NSEvent.addLocalMonitorForEvents(matching: [
            .mouseMoved,
            .leftMouseDown,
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
        case .mouseMoved, .leftMouseDown:
            controller.revealPillAndScheduleHide()
            return event
        case .keyDown:
            if event.keyCode == 48 { // Tab reveals pill
                controller.revealPillAndScheduleHide()
                return event
            }
            if event.keyCode == 53 { // Escape exits fullscreen ONLY; never closes windowed Play window
                if controller.isFullScreen, !controller.isCloseDialogOpen {
                    targetWindow.toggleFullScreen(nil)
                    return nil
                }
                return event
            }
            return event
        default:
            return event
        }
    }

    private func tearDownMonitor() {
        if let monitor = eventMonitor {
            NSEvent.removeMonitor(monitor)
            eventMonitor = nil
        }
        controller.cancelAutoHide()
    }
}

@MainActor
private final class PlayWindowDelegate: NSObject, NSWindowDelegate {
    private let controller: PlayWindowController
    private let onUserClosed: @MainActor () -> Void
    private let onVisibilityChanged: @MainActor (Bool, Bool) -> Void

    init(
        controller: PlayWindowController,
        onUserClosed: @escaping @MainActor () -> Void,
        onVisibilityChanged: @escaping @MainActor (Bool, Bool) -> Void
    ) {
        self.controller = controller
        self.onUserClosed = onUserClosed
        self.onVisibilityChanged = onVisibilityChanged
    }

    func windowWillClose(_: Notification) {
        controller.cancelAutoHide()
        onVisibilityChanged(false, false)
        if !controller.isProgrammaticClose {
            onUserClosed()
        }
    }

    func windowDidMiniaturize(_: Notification) {
        onVisibilityChanged(false, true)
    }

    func windowDidDeminiaturize(_: Notification) {
        onVisibilityChanged(true, false)
    }

    func windowDidEnterFullScreen(_: Notification) {
        controller.noteFullScreenChanged(true)
    }

    func windowDidExitFullScreen(_: Notification) {
        controller.noteFullScreenChanged(false)
    }
}
