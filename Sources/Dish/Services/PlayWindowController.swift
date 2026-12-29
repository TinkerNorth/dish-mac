// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import AppKit
import DishCore
import DishEngine
import DishTokens
import Observation
import QuartzCore
import SwiftUI

/// Default D-94/D-96 Play window size: `1280 × 720`, clamped to 85% of the available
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

/// Active screen physical pixel resolution, maximum refresh rate (up to 240 Hz+),
/// and live/potential EDR HDR10 capability for Protocol 6/7/8 `viewer` negotiation
/// and D-103 `Auto (Max display)` summaries.
@MainActor
func currentDisplayMetrics(for window: NSWindow? = nil) -> ScreenDisplayMetrics {
    let screen = window?.screen ?? NSScreen.main ?? NSScreen.screens.first
    let displayId = screen.flatMap(cgDisplayId(for:))
    let mode = displayId.flatMap { CGDisplayCopyDisplayMode($0) }

    let scale = screen?.backingScaleFactor ?? 2.0
    let frame = screen?.frame ?? CGRect(x: 0, y: 0, width: 1920, height: 1080)
    let fallbackWidth = max(640, Int((frame.width * scale).rounded()))
    let fallbackHeight = max(360, Int((frame.height * scale).rounded()))
    let pixelWidth = mode.map { max(640, $0.pixelWidth) } ?? fallbackWidth
    let pixelHeight = mode.map { max(360, $0.pixelHeight) } ?? fallbackHeight

    let screenMaxFps = screen?.maximumFramesPerSecond ?? 60
    let modeFps = mode.map { Int($0.refreshRate.rounded()) } ?? 0
    let probedMaxFps = displayId.map {
        maxDisplayModeRefreshHz(displayId: $0, pixelWidth: pixelWidth, pixelHeight: pixelHeight)
    } ?? 0
    let refreshHz = max(30, min(480, max(screenMaxFps, max(modeFps, probedMaxFps))))

    let currentEdr = screen?.maximumExtendedDynamicRangeColorComponentValue ?? 1.0
    let potentialEdr = screen?.maximumPotentialExtendedDynamicRangeColorComponentValue ?? 1.0
    let peakEdr = max(currentEdr, potentialEdr)
    let supportsHdr10 = peakEdr > 1.0
    let isHdrCurrentlyActive = currentEdr > 1.0
    let maxLuminanceNits: Int? = supportsHdr10
        ? min(10000, max(200, Int((peakEdr * 100.0).rounded())))
        : nil

    return ScreenDisplayMetrics(
        width: pixelWidth,
        height: pixelHeight,
        refreshHz: refreshHz,
        supportsHdr10: supportsHdr10,
        isHdrCurrentlyActive: isHdrCurrentlyActive,
        maxLuminanceNits: maxLuminanceNits
    )
}

@MainActor
private func cgDisplayId(for screen: NSScreen) -> CGDirectDisplayID? {
    let key = NSDeviceDescriptionKey("NSScreenNumber")
    guard let number = screen.deviceDescription[key] as? NSNumber else { return nil }
    return CGDirectDisplayID(number.uint32Value)
}

private func maxDisplayModeRefreshHz(displayId: CGDirectDisplayID, pixelWidth: Int, pixelHeight: Int) -> Int {
    guard let modes = CGDisplayCopyAllDisplayModes(displayId, nil) as? [CGDisplayMode] else { return 0 }
    var best = 0
    for candidate in modes where candidate.pixelWidth == pixelWidth && candidate.pixelHeight == pixelHeight {
        let hz = Int(candidate.refreshRate.rounded())
        if hz > best {
            best = hz
        }
    }
    return best
}

/// Outcome of handling the keyboard `Escape` key in the D-96 Play window.
/// macOS Tier 1 (`ERR-UX-09`, `DIV-MAC-06`): strictly keyboard-driven (never Gamepad `B`).
enum PlayEscapeAction: Equatable {
    /// Let an open confirmation dialog dismiss itself.
    case passToDialog
    /// Closed a child popover while keeping the command bar visible.
    case dismissedPopover
    /// Dismissed the on-demand command overlay (key consumed).
    case dismissedOverlay
    /// Exited native macOS fullscreen because the overlay was hidden (key consumed).
    case exitFullScreen
    /// Summoned the on-demand command overlay in windowed mode (key consumed).
    case summonedOverlay
}

/// Every non-sheet popover anchored to the Play Command Overlay (backed by pure `PlayOverlaySubmenu`).
typealias PlayOverlayPopoverKind = PlayOverlaySubmenu

/// Coordinates the dedicated Play `NSWindow` lifecycle, native Space fullscreen,
/// pure `PlayOverlayStack` LIFO state (zero-chrome-at-rest, universal auto-hide holds,
/// `InputOwnershipReducer` pause notification), 4 s idle auto-hide, cursor hiding
/// in fullscreen without revealing the overlay, and exact keyboard `Escape` precedence.
@MainActor
@Observable
final class PlayWindowController {

    private(set) var isFullScreen = false
    private(set) var isKeyWindow = false
    /// Pure LIFO overlay stack (`PlayOverlayStack` from `DishCore`).
    private(set) var overlayStack = PlayOverlayStack()
    /// Top safe-area inset in fullscreen on notched MacBooks so top HUD/bars clear the camera housing (M-11).
    private(set) var topSafeAreaInset: CGFloat = 0
    var requestCloseAppSheet = false
    var requestForceCloseAppSheet = false
    var requestToggleVirtualKeyboard = false

    @ObservationIgnored weak var window: NSWindow?
    @ObservationIgnored var isProgrammaticClose = false
    @ObservationIgnored var onInteractionBlockedChanged: ((Bool) -> Void)?
    @ObservationIgnored private var lastReportedInteractionBlocked = false
    @ObservationIgnored private var autoHideTimer: Timer?
    @ObservationIgnored private var lastActivityTime: CFTimeInterval = 0
    @ObservationIgnored private var isCursorHidden = false

    static let autoHideDelay: TimeInterval = 4.0

    /// D-96: zero persistent chrome at rest — hidden until explicitly summoned.
    var overlayVisible: Bool {
        overlayStack.isCommandBarVisible
    }

    var activePopover: PlayOverlayPopoverKind? {
        overlayStack.topSubmenu
    }

    var isHoveringOverlay: Bool {
        overlayStack.holds.contains(.hover)
    }

    var isCloseDialogOpen: Bool {
        get {
            if case .closeApp = overlayStack.topConfirmation {
                return true
            }
            return false
        }
        set {
            if newValue {
                sendOverlayEvent(.openConfirmation(.closeApp(appId: "", appName: "", viewerCount: 1)))
            } else if isCloseDialogOpen {
                sendOverlayEvent(.dismissConfirmation)
            }
        }
    }

    var isForceCloseDialogOpen: Bool {
        get {
            if case .forceCloseApp = overlayStack.topConfirmation {
                return true
            }
            return false
        }
        set {
            if newValue {
                sendOverlayEvent(.openConfirmation(.forceCloseApp(appId: "", appName: "")))
            } else if isForceCloseDialogOpen {
                sendOverlayEvent(.dismissConfirmation)
            }
        }
    }

    /// Internal test seam verifying `.mouseMoved` coalesces into a single `Timer` instance.
    var activeHideTimerIdentity: ObjectIdentifier? {
        autoHideTimer.map(ObjectIdentifier.init)
    }

    var hasBlockingModalOrPopover: Bool {
        overlayStack.hasBlockingModalOrPopover
    }

    var shouldPauseAutoHide: Bool {
        !overlayStack.layers.isEmpty
            || !overlayStack.holds.isEmpty
            || NSWorkspace.shared.isVoiceOverEnabled
    }

    func setHoveringOverlay(_ hovering: Bool) {
        guard isHoveringOverlay != hovering else { return }
        sendOverlayEvent(.setHold(.hover, active: hovering))
    }

    func setKeyboardFocused(_ focused: Bool) {
        guard overlayStack.holds.contains(.keyboardFocus) != focused else { return }
        sendOverlayEvent(.setHold(.keyboardFocus, active: focused))
    }

    func setAutoHideHold(_ hold: PlayOverlayAutoHideHold, active: Bool) {
        sendOverlayEvent(.setHold(hold, active: active))
    }

    func popoverBinding(for kind: PlayOverlayPopoverKind) -> Binding<Bool> {
        Binding(
            get: { self.overlayStack.topSubmenu == kind },
            set: { [weak self] presented in
                self?.setPopoverOpen(kind, open: presented)
            }
        )
    }

    func togglePopover(_ kind: PlayOverlayPopoverKind) {
        if overlayStack.topSubmenu == kind {
            setPopoverOpen(kind, open: false)
        } else {
            setPopoverOpen(kind, open: true)
        }
    }

    func setPopoverOpen(_ kind: PlayOverlayPopoverKind, open: Bool) {
        if open {
            sendOverlayEvent(.openSubmenu(kind))
        } else if overlayStack.topSubmenu == kind {
            sendOverlayEvent(.closeSubmenu(kind))
        } else {
            sendOverlayEvent(.setHold(.popover(kind), active: false))
        }
    }

    func setMenuOpen(_ open: Bool) {
        setAutoHideHold(.appKitMenu, active: open)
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

    /// Explicitly summon the D-96 video-player command overlay (click picture,
    /// windowed `Escape`, `Tab`, or Play menu) and arm the 4 s idle timer.
    func summonOverlay() {
        showCursorIfHidden()
        sendOverlayEvent(.summon)
    }

    /// Explicitly dismiss the command overlay back to clean video.
    func dismissOverlay() {
        sendOverlayEvent(.hideCommandBar)
    }

    /// Single-click picture toggles the on-demand command overlay.
    func toggleOverlay() {
        if overlayVisible {
            dismissOverlay()
        } else {
            summonOverlay()
        }
    }

    /// D-96: passive mouse movement NEVER summons the command overlay; in
    /// fullscreen it only unhides the cursor and coalesces into the single
    /// idle timer via a timestamp update (zero per-event timer/Task allocations).
    func handleMouseMoved() {
        showCursorIfHidden()
        lastActivityTime = CACurrentMediaTime()
        if autoHideTimer == nil, overlayVisible || isFullScreen, !shouldPauseAutoHide {
            armAutoHideTimer(delay: Self.autoHideDelay)
        }
    }

    /// D-96 exact keyboard `Escape` precedence (strictly keyboard, NEVER Gamepad `B`, `ERR-UX-09`):
    /// 1. pass to open confirmation dialog or open AppKit NSMenu (`NAV-MAC-12`) ->
    /// 2. close open child popover while keeping Command Overlay visible and resetting 4 s timer (`NAV-MAC-1`) ->
    /// 3. dismiss command overlay -> 4. exit fullscreen when overlay hidden ->
    /// 5. summon overlay when windowed & hidden.
    @discardableResult
    func handleEscapeKey(hasOpenAppKitMenu: Bool = false) -> PlayEscapeAction {
        if isCloseDialogOpen || isForceCloseDialogOpen || hasOpenAppKitMenu || overlayStack.holds.contains(.appKitMenu) {
            return .passToDialog
        }
        let hadSubmenu = overlayStack.topSubmenu != nil
        let hadBar = overlayStack.isCommandBarVisible
        let step = reducePlayOverlay(
            overlayStack,
            .cancelPressed(hasOpenAppKitMenu: hasOpenAppKitMenu, isFullScreen: isFullScreen, summonWhenEmpty: true)
        )
        overlayStack = step.state
        notifyInteractionBlockedIfChanged()
        lastActivityTime = CACurrentMediaTime()
        reconcileAutoHideTimer()
        if step.effects.contains(.exitFullScreen) {
            return .exitFullScreen
        }
        if step.effects.contains(.passToSystemMenu) {
            return .passToDialog
        }
        if hadSubmenu {
            return .dismissedPopover
        }
        if hadBar, !overlayStack.isCommandBarVisible {
            return .dismissedOverlay
        }
        return .summonedOverlay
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

    /// Summons the Play Command Overlay and opens the specified child popover directly (`D-110`).
    func summonAndOpenPopover(_ kind: PlayOverlayPopoverKind) {
        showCursorIfHidden()
        sendOverlayEvent(.openSubmenu(kind))
    }

    /// Single-press Virtual Keyboard toggle (`NAV-MAC-2`): opens Command Overlay + OSK popover atomically on first press.
    func requestToggleVirtualKeyboardPopover() {
        if overlayStack.topSubmenu == .virtualKeyboard {
            setPopoverOpen(.virtualKeyboard, open: false)
        } else {
            showCursorIfHidden()
            sendOverlayEvent(.openSubmenu(.virtualKeyboard))
        }
    }

    func noteFullScreenChanged(_ fullScreen: Bool) {
        isFullScreen = fullScreen
        if !fullScreen {
            showCursorIfHidden()
        }
        lastActivityTime = CACurrentMediaTime()
        reconcileAutoHideTimer()
    }

    func cancelAutoHide() {
        autoHideTimer?.invalidate()
        autoHideTimer = nil
        overlayStack.holds.removeAll()
        notifyInteractionBlockedIfChanged()
        showCursorIfHidden()
    }

    private func sendOverlayEvent(_ event: PlayOverlayEvent) {
        overlayStack = reducePlayOverlay(overlayStack, event).state
        notifyInteractionBlockedIfChanged()
        lastActivityTime = CACurrentMediaTime()
        reconcileAutoHideTimer()
    }

    private func notifyInteractionBlockedIfChanged() {
        let blocked = overlayStack.isBlockingRemoteInput
        guard blocked != lastReportedInteractionBlocked else { return }
        lastReportedInteractionBlocked = blocked
        onInteractionBlockedChanged?(blocked)
    }

    private func reconcileAutoHideTimer() {
        guard overlayVisible || isFullScreen else {
            autoHideTimer?.invalidate()
            autoHideTimer = nil
            return
        }
        if shouldPauseAutoHide {
            autoHideTimer?.invalidate()
            autoHideTimer = nil
            showCursorIfHidden()
            return
        }
        let elapsed = CACurrentMediaTime() - lastActivityTime
        let remaining = max(0.05, Self.autoHideDelay - elapsed)
        armAutoHideTimer(delay: remaining)
    }

    private func armAutoHideTimer(delay: TimeInterval) {
        autoHideTimer?.invalidate()
        autoHideTimer = Self.makeAutoHideTimer(delay: delay) { [weak self] in
            Task { @MainActor [weak self] in
                self?.handleAutoHideTimerFired()
            }
        }
    }

    private func handleAutoHideTimerFired() {
        autoHideTimer = nil
        guard overlayVisible || isFullScreen, !shouldPauseAutoHide else { return }
        let remaining = Self.autoHideDelay - (CACurrentMediaTime() - lastActivityTime)
        if remaining > 0.05 {
            armAutoHideTimer(delay: remaining)
            return
        }
        if overlayVisible {
            overlayStack = reducePlayOverlay(overlayStack, .autoHideTimerFired).state
            notifyInteractionBlockedIfChanged()
            if isFullScreen {
                hideCursor()
            }
        } else if isFullScreen {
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
