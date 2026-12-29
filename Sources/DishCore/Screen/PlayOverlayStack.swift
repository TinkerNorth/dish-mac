// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.
//
// Pure LIFO Play Overlay stack reducer (arch/03 Phase 0, NAV-MAC-1/2/12).
// Owns command bar visibility, active submenu/popover, active confirmation
// dialog, external auto-hide holds, and exact Escape precedence without UI
// framework imports.

import Foundation

/// Non-sheet popover anchored to the Play Command Overlay (`MAC-P0-3`, `NAV-MAC-1`).
public enum PlayOverlaySubmenu: String, Hashable, Sendable, CaseIterable {
    case audioStream
    case videoStream
    case apps
    case display
    case specialKeys
    case clipboard
    case virtualKeyboard
    case destination
    case roster
}

/// Modal confirmation stacked above Play chrome.
public enum PlayOverlayConfirmation: Equatable, Hashable, Sendable {
    case closeApp(appId: String, appName: String, viewerCount: Int)
    case forceCloseApp(appId: String, appName: String)
    case takeOverStream(connectionId: String, appId: String?)
}

/// One stacked layer above the Play Command Overlay bar.
public enum PlayOverlayLayer: Equatable, Hashable, Sendable {
    case submenu(PlayOverlaySubmenu)
    case confirmation(PlayOverlayConfirmation)

    public var isSubmenu: Bool {
        if case .submenu = self {
            return true
        }
        return false
    }

    public var isConfirmation: Bool {
        if case .confirmation = self {
            return true
        }
        return false
    }
}

/// External non-popover reason pausing the 4 s Play overlay auto-hide timer.
public enum PlayOverlayAutoHideHold: Hashable, Sendable {
    case hover
    case keyboardFocus
    case appKitMenu
    case voiceOver
    case popover(PlayOverlaySubmenu)
}

/// Pure side effects requested by `reducePlayOverlay`.
public enum PlayOverlayEffect: Equatable, Sendable {
    case armAutoHideTimer
    case cancelAutoHideTimer
    case passToSystemMenu
    case exitFullScreen
}

/// Events accepted by `reducePlayOverlay`.
public enum PlayOverlayEvent: Equatable, Sendable {
    case summon
    case hideCommandBar
    case toggleCommandBar
    case openSubmenu(PlayOverlaySubmenu)
    case closeSubmenu(PlayOverlaySubmenu)
    case toggleSubmenu(PlayOverlaySubmenu)
    case openConfirmation(PlayOverlayConfirmation)
    case dismissConfirmation
    case setHold(PlayOverlayAutoHideHold, active: Bool)
    case cancelPressed(hasOpenAppKitMenu: Bool, isFullScreen: Bool, summonWhenEmpty: Bool)
    case autoHideTimerFired
    case sessionEnded
}

/// Single authoritative Play overlay stack state.
public struct PlayOverlayStack: Equatable, Sendable {
    public var isCommandBarVisible: Bool
    public var layers: [PlayOverlayLayer]
    public var holds: Set<PlayOverlayAutoHideHold>

    public init(
        isCommandBarVisible: Bool = false,
        layers: [PlayOverlayLayer] = [],
        holds: Set<PlayOverlayAutoHideHold> = []
    ) {
        self.isCommandBarVisible = isCommandBarVisible
        self.layers = layers
        self.holds = holds
    }

    public var topSubmenu: PlayOverlaySubmenu? {
        for layer in layers.reversed() {
            if case let .submenu(submenu) = layer {
                return submenu
            }
        }
        return nil
    }

    public var topConfirmation: PlayOverlayConfirmation? {
        for layer in layers.reversed() {
            if case let .confirmation(confirmation) = layer {
                return confirmation
            }
        }
        return nil
    }

    /// True whenever ANY Play chrome owns input (drives `InputOwnershipReducer`!).
    public var isBlockingRemoteInput: Bool {
        isCommandBarVisible || !layers.isEmpty || holds.contains(.appKitMenu)
    }

    /// True when any popover, confirmation dialog, or AppKit menu blocks auto-hide.
    public var hasBlockingModalOrPopover: Bool {
        !layers.isEmpty || holds.contains(.appKitMenu) || hasPopoverHold
    }

    /// Auto-hide runs ONLY when command bar is open, zero layers are stacked,
    /// and zero external holds are active.
    public var shouldAutoHideTimerRun: Bool {
        isCommandBarVisible && layers.isEmpty && holds.isEmpty
    }

    private var hasPopoverHold: Bool {
        holds.contains { hold in
            if case .popover = hold {
                return true
            }
            return false
        }
    }
}

/// Pure Play overlay transition function.
/// Note: `setHold` and `openConfirmation` NEVER fabricate `isCommandBarVisible = true`.
public func reducePlayOverlay(
    _ state: PlayOverlayStack,
    _ event: PlayOverlayEvent
) -> (state: PlayOverlayStack, effects: [PlayOverlayEffect]) {
    var next = state
    switch event {
    case .summon:
        next.isCommandBarVisible = true
        return (next, timerEffects(for: next))
    case .hideCommandBar:
        next.isCommandBarVisible = false
        next.layers.removeAll(where: \.isSubmenu)
        return (next, [.cancelAutoHideTimer])
    case .toggleCommandBar:
        return reducePlayOverlay(state, state.isCommandBarVisible ? .hideCommandBar : .summon)
    case let .openSubmenu(submenu):
        return openSubmenuLayer(next, submenu: submenu)
    case let .closeSubmenu(submenu):
        next.layers.removeAll { $0 == .submenu(submenu) }
        return (next, timerEffects(for: next))
    case let .toggleSubmenu(submenu):
        return toggleSubmenuLayer(next, submenu: submenu)
    case let .openConfirmation(confirmation):
        next.layers.removeAll(where: \.isConfirmation)
        next.layers.append(.confirmation(confirmation))
        return (next, [.cancelAutoHideTimer])
    case .dismissConfirmation:
        next.layers.removeAll(where: \.isConfirmation)
        return (next, timerEffects(for: next))
    case let .setHold(hold, active):
        return updateHold(next, hold: hold, active: active)
    case let .cancelPressed(hasOpenAppKitMenu, isFullScreen, summonWhenEmpty):
        return reduceCancelPressed(
            next,
            hasOpenAppKitMenu: hasOpenAppKitMenu,
            isFullScreen: isFullScreen,
            summonWhenEmpty: summonWhenEmpty
        )
    case .autoHideTimerFired:
        guard next.shouldAutoHideTimerRun else { return (next, []) }
        next.isCommandBarVisible = false
        return (next, [.cancelAutoHideTimer])
    case .sessionEnded:
        let keepVoiceOver = next.holds.contains(.voiceOver)
        return (PlayOverlayStack(holds: keepVoiceOver ? [.voiceOver] : []), [.cancelAutoHideTimer])
    }
}

private func openSubmenuLayer(
    _ state: PlayOverlayStack,
    submenu: PlayOverlaySubmenu
) -> (state: PlayOverlayStack, effects: [PlayOverlayEffect]) {
    var next = state
    next.isCommandBarVisible = true
    replaceSubmenu(&next, with: submenu)
    return (next, [.cancelAutoHideTimer])
}

private func toggleSubmenuLayer(
    _ state: PlayOverlayStack,
    submenu: PlayOverlaySubmenu
) -> (state: PlayOverlayStack, effects: [PlayOverlayEffect]) {
    var next = state
    if next.topSubmenu == submenu {
        next.layers.removeAll { $0 == .submenu(submenu) }
        return (next, timerEffects(for: next))
    }
    next.isCommandBarVisible = true
    replaceSubmenu(&next, with: submenu)
    return (next, [.cancelAutoHideTimer])
}

private func updateHold(
    _ state: PlayOverlayStack,
    hold: PlayOverlayAutoHideHold,
    active: Bool
) -> (state: PlayOverlayStack, effects: [PlayOverlayEffect]) {
    var next = state
    if active {
        next.holds.insert(hold)
    } else {
        next.holds.remove(hold)
    }
    return (next, timerEffects(for: next))
}

private func reduceCancelPressed(
    _ state: PlayOverlayStack,
    hasOpenAppKitMenu: Bool,
    isFullScreen: Bool,
    summonWhenEmpty: Bool
) -> (state: PlayOverlayStack, effects: [PlayOverlayEffect]) {
    var next = state
    if let top = next.layers.last, case .confirmation = top {
        next.layers.removeLast()
        return (next, timerEffects(for: next))
    }
    if hasOpenAppKitMenu || next.holds.contains(.appKitMenu) {
        return (next, [.passToSystemMenu])
    }
    if let top = next.layers.last, case .submenu = top {
        next.layers.removeLast()
        return (next, timerEffects(for: next))
    }
    if next.isCommandBarVisible {
        next.isCommandBarVisible = false
        return (next, [.cancelAutoHideTimer])
    }
    if isFullScreen {
        return (next, [.exitFullScreen])
    }
    if summonWhenEmpty {
        next.isCommandBarVisible = true
        return (next, timerEffects(for: next))
    }
    return (next, [])
}

private func replaceSubmenu(_ state: inout PlayOverlayStack, with submenu: PlayOverlaySubmenu) {
    state.layers.removeAll(where: \.isSubmenu)
    let insertIndex = state.layers.firstIndex(where: \.isConfirmation) ?? state.layers.endIndex
    state.layers.insert(.submenu(submenu), at: insertIndex)
}

private func timerEffects(for state: PlayOverlayStack) -> [PlayOverlayEffect] {
    state.shouldAutoHideTimerRun ? [.armAutoHideTimer] : [.cancelAutoHideTimer]
}
