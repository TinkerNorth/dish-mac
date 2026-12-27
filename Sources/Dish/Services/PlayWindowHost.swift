// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import AppKit
import DishEngine
import DishTokens
import Observation
import QuartzCore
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

/// Active screen pixel resolution, refresh rate, and HDR10/EDR capability for
/// Protocol 6 `viewer` negotiation.
@MainActor
func currentDisplayMetrics() -> ScreenDisplayMetrics {
    let screen = NSScreen.main ?? NSScreen.screens.first
    let scale = screen?.backingScaleFactor ?? 2.0
    let frame = screen?.frame ?? CGRect(x: 0, y: 0, width: 1920, height: 1080)
    let width = max(640, Int((frame.width * scale).rounded()))
    let height = max(360, Int((frame.height * scale).rounded()))
    let refreshHz = max(60, screen?.maximumFramesPerSecond ?? 60)
    let maxEdr = screen?.maximumPotentialExtendedDynamicRangeColorComponentValue ?? 1.0
    let supportsHdr10 = maxEdr > 1.0
    let maxLuminanceNits: Int? = supportsHdr10
        ? min(10000, max(200, Int((maxEdr * 100.0).rounded())))
        : nil
    return ScreenDisplayMetrics(
        width: width,
        height: height,
        refreshHz: refreshHz,
        supportsHdr10: supportsHdr10,
        maxLuminanceNits: maxLuminanceNits
    )
}

/// Coordinates the dedicated Play `NSWindow` lifecycle, native Space fullscreen,
/// 3 s pointer-stillness auto-hide, cursor hiding, and `Escape` fullscreen exit (D-94).
@MainActor
@Observable
final class PlayWindowController {

    private(set) var isFullScreen = false
    private(set) var isKeyWindow = false
    private(set) var pillVisible = true
    var isCloseDialogOpen = false
    var requestCloseAppSheet = false

    @ObservationIgnored weak var window: NSWindow?
    @ObservationIgnored var isProgrammaticClose = false
    @ObservationIgnored private var forceKeepVisible = false
    @ObservationIgnored private(set) var isHoveringPill = false
    @ObservationIgnored private var isKeyboardFocused = false
    @ObservationIgnored private var isMenuOpen = false
    @ObservationIgnored private var hideTimer: Timer?
    @ObservationIgnored private var lastActivityTime: CFTimeInterval = 0
    @ObservationIgnored private var isCursorHidden = false

    static let autoHideDelay: TimeInterval = 3.0

    /// Internal test seam verifying `.mouseMoved` coalesces into a single `Timer` instance.
    var activeHideTimerIdentity: ObjectIdentifier? {
        hideTimer.map(ObjectIdentifier.init)
    }

    var shouldKeepPillVisible: Bool {
        forceKeepVisible
            || isHoveringPill
            || isKeyboardFocused
            || isMenuOpen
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

    func setMenuOpen(_ open: Bool) {
        guard isMenuOpen != open else { return }
        isMenuOpen = open
        reconcilePillVisibility()
    }

    func noteKeyWindowChanged(_ key: Bool) {
        guard isKeyWindow != key else { return }
        isKeyWindow = key
    }

    func revealPillAndScheduleHide() {
        if !pillVisible {
            pillVisible = true
        }
        showCursorIfHidden()
        lastActivityTime = CACurrentMediaTime()
        if hideTimer == nil, !shouldKeepPillVisible {
            armHideTimer(delay: Self.autoHideDelay)
        }
    }

    /// Coalesced `.mouseMoved` handler: updates a monotonic timestamp and unhides
    /// the cursor only if hidden without invalidating/allocating a `Timer` or
    /// firing redundant `@Observable` writes on every pointer event.
    func handleMouseMoved() {
        showCursorIfHidden()
        lastActivityTime = CACurrentMediaTime()
        if !pillVisible {
            pillVisible = true
        }
        if hideTimer == nil, !shouldKeepPillVisible {
            armHideTimer(delay: Self.autoHideDelay)
        }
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
            showCursorIfHidden()
        }
        lastActivityTime = CACurrentMediaTime()
        reconcilePillVisibility()
    }

    func cancelAutoHide() {
        hideTimer?.invalidate()
        hideTimer = nil
        isMenuOpen = false
        showCursorIfHidden()
    }

    private func reconcilePillVisibility() {
        if shouldKeepPillVisible {
            hideTimer?.invalidate()
            hideTimer = nil
            if !pillVisible {
                pillVisible = true
            }
            showCursorIfHidden()
        } else {
            lastActivityTime = CACurrentMediaTime()
            scheduleHideIfAllowed()
        }
    }

    private func scheduleHideIfAllowed() {
        guard !shouldKeepPillVisible else {
            hideTimer?.invalidate()
            hideTimer = nil
            return
        }
        let elapsed = CACurrentMediaTime() - lastActivityTime
        let remaining = max(0.05, Self.autoHideDelay - elapsed)
        armHideTimer(delay: remaining)
    }

    private func armHideTimer(delay: TimeInterval) {
        hideTimer?.invalidate()
        hideTimer = Self.makeAutoHideTimer(delay: delay) { [weak self] in
            Task { @MainActor [weak self] in
                self?.handleHideTimerFired()
            }
        }
    }

    private func handleHideTimerFired() {
        hideTimer = nil
        guard !shouldKeepPillVisible else { return }
        let remaining = Self.autoHideDelay - (CACurrentMediaTime() - lastActivityTime)
        if remaining > 0.05 {
            armHideTimer(delay: remaining)
            return
        }
        if pillVisible {
            pillVisible = false
        }
        if isFullScreen {
            hideCursor()
        }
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
/// `pictureGround`, `480 × 270` content floor, clamped `DishPlayWindow` frame restore,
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

        // D-94: dark chrome, black letterbox ground, native fullscreen, 480 × 270 content min.
        window.appearance = NSAppearance(named: .darkAqua)
        window.backgroundColor = NSColor(DishTheme.pictureGround)
        window.collectionBehavior.insert(.fullScreenPrimary)
        let minContentSize = NSSize(width: DishSize.playWindowMinWidth, height: DishSize.playWindowMinHeight)
        window.contentMinSize = minContentSize
        configureInitialFrame(for: window, minContentSize: minContentSize)

        installWindowObservers(for: window)
        installEventMonitor(for: window)
        onVisibilityChanged(true, window.isMiniaturized)
        controller.revealPillAndScheduleHide()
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
            if view.configuredWindow?.isKeyWindow == true || view.controller.isHoveringPill {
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
        case .mouseMoved:
            controller.handleMouseMoved()
            return event
        case .leftMouseDown:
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
