// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import AppKit
import DishCore
import Foundation

/// Pure window-scoping predicate ensuring horizontal 2-finger trackpad scroll in
/// the Play window NEVER pops navigation in the background main window (M-07).
func canSwipeBackInWindow(
    windowIdentifier: NSUserInterfaceItemIdentifier?,
    hasAttachedSheet: Bool,
    sampleWindowNumber: Int,
    keyWindowNumber: Int
) -> Bool {
    windowIdentifier == DishWindowIdentifier.main
        && !hasAttachedSheet
        && sampleWindowNumber == keyWindowNumber
}

/// Pure swipe-back gate: suppresses 2-finger back swipe at root, on welcome,
/// while a Custom Connection, Pairing, Moonlight PIN, Multi-Stream Join, or Apply
/// overlay is active, or during a leave guard (`NAV-MAC-8`).
func canSwipeBack(
    navigation: NavigationState,
    customConnectionPresented: Bool,
    applyProgress: ApplyProgress,
    hasBlockingOverlay: Bool = false
) -> Bool {
    !navigation.path.isEmpty
        && !navigation.showingWelcome
        && !customConnectionPresented
        && !hasBlockingOverlay
        && applyProgress == .idle
        && navigation.pendingLeaveGuard == nil
}

/// Pure horizontal 2-finger trackpad back-swipe recognizer (K-5).
/// Tracks one continuous gesture from `.began` to `.ended`, ignores momentum
/// inertia, enforces horizontal dominance over vertical scroll, mirrors for RTL,
/// and fires at most once per gesture.
struct SwipeBackRecognizer: Equatable, Sendable {
    static let triggerThreshold: CGFloat = 60
    static let horizontalDominanceRatio: CGFloat = 1.5

    private(set) var tracking = false
    private(set) var firedInGesture = false
    private(set) var accumulatedX: CGFloat = 0
    private(set) var accumulatedY: CGFloat = 0

    mutating func reset() {
        tracking = false
        firedInGesture = false
        accumulatedX = 0
        accumulatedY = 0
    }

    /// Consumes one scroll-wheel sample and returns `true` on the exact sample
    /// that crosses the back-swipe threshold.
    mutating func consume(
        deltaX: CGFloat,
        deltaY: CGFloat,
        hasPreciseDeltas: Bool,
        isMomentum: Bool,
        phaseBegan: Bool,
        phaseChanged: Bool,
        phaseEndedOrCancelled: Bool,
        isRTL: Bool
    ) -> Bool {
        guard hasPreciseDeltas, !isMomentum else { return false }
        if phaseBegan {
            reset()
            tracking = true
        }
        guard tracking else { return false }
        if phaseEndedOrCancelled {
            let shouldFire = !firedInGesture && crossedThreshold(isRTL: isRTL)
            reset()
            return shouldFire
        }
        guard phaseBegan || phaseChanged else { return false }
        accumulatedX += deltaX
        accumulatedY += deltaY
        if !firedInGesture, crossedThreshold(isRTL: isRTL) {
            firedInGesture = true
            return true
        }
        return false
    }

    private func crossedThreshold(isRTL: Bool) -> Bool {
        let forwardDelta = isRTL ? -accumulatedX : accumulatedX
        guard forwardDelta >= Self.triggerThreshold else { return false }
        return abs(accumulatedX) > abs(accumulatedY) * Self.horizontalDominanceRatio
    }
}

/// AppKit local `NSEvent` monitor for horizontal 2-finger back swipe (K-5).
/// Respects macOS `NSEvent.isSwipeTrackingFromScrollEventsEnabled`, RTL layout,
/// and suppresses gestures when at root or while a modal overlay/sheet is active.
@MainActor
final class SwipeBackMonitor {
    private var monitor: Any?
    private var recognizer = SwipeBackRecognizer()
    private var canGoBack: (@MainActor () -> Bool)?
    private var onBack: (@MainActor () -> Void)?

    func install(canGoBack: @escaping @MainActor () -> Bool, onBack: @escaping @MainActor () -> Void) {
        self.canGoBack = canGoBack
        self.onBack = onBack
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
            let sample = ScrollSample(event: event)
            MainActor.assumeIsolated {
                self?.handle(sample)
            }
            return event
        }
    }

    func stop() {
        if let monitor {
            NSEvent.removeMonitor(monitor)
            self.monitor = nil
        }
        recognizer.reset()
    }

    private func handle(_ sample: ScrollSample) {
        guard NSEvent.isSwipeTrackingFromScrollEventsEnabled else { return }
        guard NSApp.modalWindow == nil,
              let window = NSApp.keyWindow,
              canSwipeBackInWindow(
                  windowIdentifier: window.identifier,
                  hasAttachedSheet: window.attachedSheet != nil,
                  sampleWindowNumber: sample.windowNumber,
                  keyWindowNumber: window.windowNumber
              ),
              canGoBack?() == true else
        {
            recognizer.reset()
            return
        }
        let isRTL = NSApp.userInterfaceLayoutDirection == .rightToLeft
        let triggered = recognizer.consume(
            deltaX: sample.deltaX,
            deltaY: sample.deltaY,
            hasPreciseDeltas: sample.hasPreciseDeltas,
            isMomentum: sample.isMomentum,
            phaseBegan: sample.phaseBegan,
            phaseChanged: sample.phaseChanged,
            phaseEndedOrCancelled: sample.phaseEndedOrCancelled,
            isRTL: isRTL
        )
        if triggered {
            onBack?()
        }
    }
}

private struct ScrollSample: Sendable {
    let windowNumber: Int
    let deltaX: CGFloat
    let deltaY: CGFloat
    let hasPreciseDeltas: Bool
    let isMomentum: Bool
    let phaseBegan: Bool
    let phaseChanged: Bool
    let phaseEndedOrCancelled: Bool

    init(event: NSEvent) {
        windowNumber = event.windowNumber
        deltaX = event.scrollingDeltaX
        deltaY = event.scrollingDeltaY
        hasPreciseDeltas = event.hasPreciseScrollingDeltas
        isMomentum = !event.momentumPhase.isEmpty
        phaseBegan = event.phase.contains(.began)
        phaseChanged = event.phase.contains(.changed)
        phaseEndedOrCancelled = event.phase.contains(.ended) || event.phase.contains(.cancelled)
    }
}
