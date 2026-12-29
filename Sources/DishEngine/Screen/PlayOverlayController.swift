// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishKernel
import Foundation
import Observation

/// Outcome of handling a keyboard cancel/`Escape` action inside `PlayOverlayController`.
package enum PlayOverlayEscapeOutcome: Equatable, Sendable {
    case passToDialog
    case dismissedPopover
    case dismissedOverlay
    case exitFullScreen
    case summonedOverlay
}

/// First-class sibling controller owning pure `PlayOverlayStack` LIFO state and
/// the 4 s idle auto-hide `MainActorTicker` cleanly outside Satellite's session
/// coordinator so Satellite and Moonlight share one protocol-agnostic overlay host.
@MainActor
@Observable
package final class PlayOverlayController {

    package static let defaultAutoHideDelay: TimeInterval = 4.0

    package private(set) var overlayStack = PlayOverlayStack()
    package private(set) var isFullScreen = false

    @ObservationIgnored private let clock: any ClockPort
    @ObservationIgnored private let ticker: any MainActorTicker
    @ObservationIgnored private let autoHideDelay: TimeInterval
    @ObservationIgnored private let isVoiceOverActive: @MainActor () -> Bool
    @ObservationIgnored private let isActivePicture: @MainActor () -> Bool
    @ObservationIgnored private var autoHideHandle: (any TickerHandle)?
    @ObservationIgnored private var lastActivityUptime: Double = 0
    @ObservationIgnored private var lastReportedInteractionBlocked = false

    @ObservationIgnored package var onInteractionBlockedChanged: (@MainActor (Bool) -> Void)?
    @ObservationIgnored package var onAutoHideCursorRequested: (@MainActor () -> Void)?
    @ObservationIgnored package var onShowCursorRequested: (@MainActor () -> Void)?

    package init(
        clock: any ClockPort = SystemClock(),
        ticker: any MainActorTicker = TimerTicker(),
        autoHideDelay: TimeInterval = PlayOverlayController.defaultAutoHideDelay,
        isVoiceOverActive: @escaping @MainActor () -> Bool = { false },
        isActivePicture: @escaping @MainActor () -> Bool = { true }
    ) {
        self.clock = clock
        self.ticker = ticker
        self.autoHideDelay = autoHideDelay
        self.isVoiceOverActive = isVoiceOverActive
        self.isActivePicture = isActivePicture
    }

    package var overlayVisible: Bool {
        overlayStack.isCommandBarVisible
    }

    package var activeSubmenu: PlayOverlaySubmenu? {
        overlayStack.topSubmenu
    }

    package var isHoveringOverlay: Bool {
        overlayStack.holds.contains(.hover)
    }

    package var isCloseDialogOpen: Bool {
        if case .closeApp = overlayStack.topConfirmation {
            return true
        }
        return false
    }

    package var isForceCloseDialogOpen: Bool {
        if case .forceCloseApp = overlayStack.topConfirmation {
            return true
        }
        return false
    }

    package var hasBlockingModalOrPopover: Bool {
        overlayStack.hasBlockingModalOrPopover
    }

    package var shouldPauseAutoHide: Bool {
        !overlayStack.layers.isEmpty
            || !overlayStack.holds.isEmpty
            || isVoiceOverActive()
    }

    /// Test seam verifying pointer movement coalesces onto a single scheduled handle.
    package var activeAutoHideHandleIdentity: ObjectIdentifier? {
        autoHideHandle.map(ObjectIdentifier.init)
    }

    package func summonOverlay() {
        onShowCursorRequested?()
        send(.summon)
    }

    package func dismissOverlay() {
        send(.hideCommandBar)
    }

    package func toggleOverlay() {
        if overlayVisible {
            dismissOverlay()
        } else {
            summonOverlay()
        }
    }

    package func openConfirmation(_ confirmation: PlayOverlayConfirmation) {
        send(.openConfirmation(confirmation))
    }

    /// Idempotent confirmation dismissal — pops ONLY `.confirmation` layers and never collapses `.commandBar`.
    package func dismissConfirmation() {
        guard overlayStack.topConfirmation != nil else { return }
        send(.dismissConfirmation)
    }

    package func setHoveringOverlay(_ hovering: Bool) {
        guard isHoveringOverlay != hovering else { return }
        send(.setHold(.hover, active: hovering))
    }

    package func setKeyboardFocused(_ focused: Bool) {
        guard overlayStack.holds.contains(.keyboardFocus) != focused else { return }
        send(.setHold(.keyboardFocus, active: focused))
    }

    package func setAutoHideHold(_ hold: PlayOverlayAutoHideHold, active: Bool) {
        send(.setHold(hold, active: active))
    }

    package func toggleSubmenu(_ kind: PlayOverlaySubmenu) {
        setSubmenuOpen(kind, open: overlayStack.topSubmenu != kind)
    }

    package func setSubmenuOpen(_ kind: PlayOverlaySubmenu, open: Bool) {
        if open {
            send(.openSubmenu(kind))
        } else if overlayStack.topSubmenu == kind {
            send(.closeSubmenu(kind))
        } else {
            send(.setHold(.popover(kind), active: false))
        }
    }

    package func summonAndOpenSubmenu(_ kind: PlayOverlaySubmenu) {
        onShowCursorRequested?()
        send(.openSubmenu(kind))
    }

    package func toggleVirtualKeyboardSubmenu() {
        if overlayStack.topSubmenu == .virtualKeyboard {
            setSubmenuOpen(.virtualKeyboard, open: false)
        } else {
            summonAndOpenSubmenu(.virtualKeyboard)
        }
    }

    package func noteFullScreenChanged(_ fullScreen: Bool) {
        isFullScreen = fullScreen
        if !fullScreen {
            onShowCursorRequested?()
        }
        lastActivityUptime = clock.uptimeSeconds()
        reconcileAutoHideTimer()
    }

    package func handlePointerActivity() {
        onShowCursorRequested?()
        lastActivityUptime = clock.uptimeSeconds()
        if autoHideHandle == nil, overlayVisible || isFullScreen, !shouldPauseAutoHide, isActivePicture() {
            armAutoHideTimer(delay: autoHideDelay)
        }
    }

    @discardableResult
    package func handleEscapeKey(hasOpenAppKitMenu: Bool = false) -> PlayOverlayEscapeOutcome {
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
        lastActivityUptime = clock.uptimeSeconds()
        reconcileAutoHideTimer()
        return classifyEscapeOutcome(step: step, hadSubmenu: hadSubmenu, hadBar: hadBar)
    }

    package func cancelAutoHide() {
        autoHideHandle?.cancel()
        autoHideHandle = nil
        overlayStack.holds.removeAll()
        notifyInteractionBlockedIfChanged()
        onShowCursorRequested?()
    }

    private func classifyEscapeOutcome(
        step: (state: PlayOverlayStack, effects: [PlayOverlayEffect]),
        hadSubmenu: Bool,
        hadBar: Bool
    ) -> PlayOverlayEscapeOutcome {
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

    private func send(_ event: PlayOverlayEvent) {
        overlayStack = reducePlayOverlay(overlayStack, event).state
        notifyInteractionBlockedIfChanged()
        lastActivityUptime = clock.uptimeSeconds()
        reconcileAutoHideTimer()
    }

    private func notifyInteractionBlockedIfChanged() {
        let blocked = overlayStack.isBlockingRemoteInput
        guard blocked != lastReportedInteractionBlocked else { return }
        lastReportedInteractionBlocked = blocked
        onInteractionBlockedChanged?(blocked)
    }

    private func reconcileAutoHideTimer() {
        guard overlayVisible || isFullScreen, isActivePicture() else {
            autoHideHandle?.cancel()
            autoHideHandle = nil
            return
        }
        if shouldPauseAutoHide {
            autoHideHandle?.cancel()
            autoHideHandle = nil
            onShowCursorRequested?()
            return
        }
        let elapsed = clock.uptimeSeconds() - lastActivityUptime
        let remaining = max(0.05, autoHideDelay - elapsed)
        armAutoHideTimer(delay: remaining)
    }

    private func armAutoHideTimer(delay: TimeInterval) {
        autoHideHandle?.cancel()
        autoHideHandle = ticker.scheduleOnce(after: delay) { [weak self] in
            self?.handleAutoHideTimerFired()
        }
    }

    private func handleAutoHideTimerFired() {
        autoHideHandle = nil
        guard overlayVisible || isFullScreen, !shouldPauseAutoHide, isActivePicture() else { return }
        let remaining = autoHideDelay - (clock.uptimeSeconds() - lastActivityUptime)
        if remaining > 0.05 {
            armAutoHideTimer(delay: remaining)
            return
        }
        if overlayVisible {
            overlayStack = reducePlayOverlay(overlayStack, .autoHideTimerFired).state
            notifyInteractionBlockedIfChanged()
            if isFullScreen {
                onAutoHideCursorRequested?()
            }
        } else if isFullScreen {
            onAutoHideCursorRequested?()
        }
    }
}
