// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import AppKit
import DishEngine
import DishTokens
import Observation
import QuartzCore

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
/// and live/potential EDR HDR10 capability for Protocol 6/7 `viewer` negotiation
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

/// Outcome of handling the `Escape` key in the D-96 Play window.
enum PlayEscapeAction: Equatable {
    /// Let an open confirmation dialog dismiss itself.
    case passToDialog
    /// Dismissed the on-demand command overlay (key consumed).
    case dismissedOverlay
    /// Exited native macOS fullscreen because the overlay was hidden (key consumed).
    case exitFullScreen
    /// Summoned the on-demand command overlay in windowed mode (key consumed).
    case summonedOverlay
}

/// Every non-sheet popover anchored to the Play Command Overlay (MAC-P0-3).
enum PlayOverlayPopoverKind: String, Hashable, Sendable, CaseIterable {
    case audioStream
    case quality
    case specialKeys
    case clipboard
    case virtualKeyboard
    case destination
    case roster
}

/// Active reason preventing the 4 s Play Command Overlay auto-hide timer from firing (MAC-P0-3).
enum PlayOverlayAutoHideHold: Hashable, Sendable {
    case appKitMenu
    case popover(PlayOverlayPopoverKind)
}

/// Coordinates the dedicated Play `NSWindow` lifecycle, native Space fullscreen,
/// D-96 zero-chrome-at-rest command overlay, 4 s idle auto-hide, cursor hiding
/// in fullscreen without revealing the overlay, and exact `Escape` precedence.
@MainActor
@Observable
final class PlayWindowController {

    private(set) var isFullScreen = false
    private(set) var isKeyWindow = false
    /// D-96: zero persistent chrome at rest — hidden until explicitly summoned.
    private(set) var overlayVisible = false
    /// Top safe-area inset in fullscreen on notched MacBooks so top HUD/bars clear the camera housing (M-11).
    private(set) var topSafeAreaInset: CGFloat = 0
    var isCloseDialogOpen = false
    var isForceCloseDialogOpen = false
    var requestCloseAppSheet = false
    var requestForceCloseAppSheet = false
    var requestToggleVirtualKeyboard = false

    @ObservationIgnored weak var window: NSWindow?
    @ObservationIgnored var isProgrammaticClose = false
    @ObservationIgnored private(set) var isHoveringOverlay = false
    @ObservationIgnored private var isKeyboardFocused = false
    @ObservationIgnored private var autoHideHolds: Set<PlayOverlayAutoHideHold> = []
    @ObservationIgnored private var autoHideTimer: Timer?
    @ObservationIgnored private var lastActivityTime: CFTimeInterval = 0
    @ObservationIgnored private var isCursorHidden = false

    static let autoHideDelay: TimeInterval = 4.0

    /// Internal test seam verifying `.mouseMoved` coalesces into a single `Timer` instance.
    var activeHideTimerIdentity: ObjectIdentifier? {
        autoHideTimer.map(ObjectIdentifier.init)
    }

    var hasBlockingModalOrPopover: Bool {
        isCloseDialogOpen || isForceCloseDialogOpen || !autoHideHolds.isEmpty
    }

    var shouldPauseAutoHide: Bool {
        isHoveringOverlay
            || isKeyboardFocused
            || !autoHideHolds.isEmpty
            || isCloseDialogOpen
            || isForceCloseDialogOpen
            || NSWorkspace.shared.isVoiceOverEnabled
    }

    func setHoveringOverlay(_ hovering: Bool) {
        guard isHoveringOverlay != hovering else { return }
        isHoveringOverlay = hovering
        reconcileOverlayTimer()
    }

    func setKeyboardFocused(_ focused: Bool) {
        guard isKeyboardFocused != focused else { return }
        isKeyboardFocused = focused
        reconcileOverlayTimer()
    }

    func setAutoHideHold(_ hold: PlayOverlayAutoHideHold, active: Bool) {
        let changed: Bool
        if active {
            changed = autoHideHolds.insert(hold).inserted
        } else {
            changed = autoHideHolds.remove(hold) != nil
        }
        guard changed else { return }
        lastActivityTime = CACurrentMediaTime()
        reconcileOverlayTimer()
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
        overlayVisible = true
        showCursorIfHidden()
        lastActivityTime = CACurrentMediaTime()
        reconcileAutoHideTimer()
    }

    /// Explicitly dismiss the command overlay back to clean video.
    func dismissOverlay() {
        overlayVisible = false
        lastActivityTime = CACurrentMediaTime()
        reconcileAutoHideTimer()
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

    /// D-96 exact `Escape` precedence:
    /// 1. close open confirmation dialog -> 2. dismiss command overlay ->
    /// 3. exit fullscreen when overlay hidden -> 4. summon overlay when windowed & hidden.
    /// `Escape` NEVER stops the stream or closes the Play window.
    @discardableResult
    func handleEscapeKey() -> PlayEscapeAction {
        if isCloseDialogOpen || isForceCloseDialogOpen {
            return .passToDialog
        }
        if overlayVisible {
            dismissOverlay()
            return .dismissedOverlay
        }
        if isFullScreen {
            return .exitFullScreen
        }
        summonOverlay()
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

    func requestToggleVirtualKeyboardPopover() {
        requestToggleVirtualKeyboard = true
        summonOverlay()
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
        autoHideHolds.removeAll()
        showCursorIfHidden()
    }

    private func reconcileOverlayTimer() {
        reconcileAutoHideTimer()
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
            overlayVisible = false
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
