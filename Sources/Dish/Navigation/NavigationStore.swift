// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishEngine
import Observation
import SwiftUI

/// The navigation machine at the app layer: it applies events, runs the
/// effects the machine returns (the rail's collapse and the welcome's
/// completion persist), and hands `NavigationSplitView` and
/// `NavigationStack` their bindings.
@MainActor
@Observable
final class NavigationStore {

    private(set) var state: NavigationState

    @ObservationIgnored private let preferences: UiPreferenceStore
    @ObservationIgnored private let onboarding: OnboardingPreferenceStore
    @ObservationIgnored private let activateWindow: @MainActor () -> Void
    @ObservationIgnored private var rootDestinationRestored = false

    init(preferences: UiPreferenceStore, onboarding: OnboardingPreferenceStore, activateWindow: @escaping @MainActor () -> Void) {
        self.preferences = preferences
        self.onboarding = onboarding
        self.activateWindow = activateWindow
        state = NavigationState(railCollapsed: preferences.railCollapsed, showingWelcome: !onboarding.welcomeCompleted)
    }

    func send(_ event: NavigationEvent) {
        if marksRootDestinationClaimed(event) {
            rootDestinationRestored = true
        }
        let step = reduceNavigation(state, event)
        state = step.state
        step.effects.forEach(run)
    }

    /// One-shot cold-launch root destination restoration. Runs at most once per
    /// process launch and yields to any prior external or user navigation
    /// (deep links, AppIntents, notifications, Dock/MenuBar reopen).
    @discardableResult
    func restoreRootDestinationIfNeeded(storedRawValue: String) -> Bool {
        guard !rootDestinationRestored else { return false }
        rootDestinationRestored = true
        guard let destination = restoredRootDestination(storedRawValue: storedRawValue, state: state) else {
            return false
        }
        send(.select(destination))
        return true
    }

    private func marksRootDestinationClaimed(_ event: NavigationEvent) -> Bool {
        switch event {
        case .select, .push, .openSetup, .openAppLibrary, .external, .welcome, .pairingCardOpened, .moonlightPinOpened:
            true
        case .pop, .popToDepth, .popToRoot, .toggleRail, .windowMetricsChanged, .guardLeave, .leaveGuard, .setupEnded,
             .rebindSlotId, .rebindConnectionId, .pruneMissingControllers, .pruneMissingConnections:
            false
        }
    }

    private func run(_ effect: NavigationEffect) {
        switch effect {
        case let .persistRail(collapsed): preferences.setRailCollapsed(collapsed)
        case .activateWindow: activateWindow()
        case .markWelcomeComplete: onboarding.markWelcomeComplete()
        }
    }

    /// The rail never hides: the split view's own sidebar button collapses
    /// it to the icon strip and back.
    var columnVisibility: Binding<NavigationSplitViewVisibility> {
        Binding(get: { .all }, set: { self.columnVisibilityChanged($0) })
    }

    private func columnVisibilityChanged(_ visibility: NavigationSplitViewVisibility) {
        if visibility != .all {
            send(.toggleRail)
        }
    }

    /// The stack's path; a pop the stack makes itself is a `pop` event.
    var path: Binding<[Page]> {
        Binding(get: { self.state.path }, set: { self.pathChanged($0) })
    }

    private func pathChanged(_ path: [Page]) {
        if path.count < state.path.count {
            if path.isEmpty {
                send(.popToRoot)
            } else if path.count == state.path.count - 1 {
                send(.pop)
            } else {
                // NAV-MAC-11: reconcile arbitrary multi-pop counts atomically.
                send(.popToDepth(path.count))
            }
            return
        }
        if path.count > state.path.count, let page = path.last {
            send(.push(page))
        }
    }
}
