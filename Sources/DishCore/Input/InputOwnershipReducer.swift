// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.
//
// Pure Play input-ownership reducer (arch/03 Phase 0, APP-EDGE-06, LH-XPLAT-13).
// Decides whether PadFeed forwards directly, feeds DesktopVirtualMouseDriver,
// or pauses behind Play overlays/popovers/OSK/sleep — written as one atomic word.

import Foundation

/// Authoritative input routing mode for all physical `PadFeed`s.
public enum PadFeedOwnershipMode: Equatable, Hashable, Sendable {
    /// Normal controller bridge (no active Play session): raw pass-through, no Play chords.
    case bridgePassThrough
    /// Unobstructed live Play in Game Mode: forwards reports/motion/touchpad with zero-leak chords.
    case playGameWithChords
    /// Unobstructed live Play in Desktop Mode: suppresses raw host pad/motion/touchpad and drives virtual mouse.
    case playDesktopVirtualMouse
    /// Play overlay/popover/dialog/OSK open or displays asleep: suppresses host pad/motion/touchpad and pauses virtual mouse.
    case suppressedForUi
}

/// Inputs to `resolveInputOwnership(_:)`.
public struct InputOwnershipFacts: Equatable, Sendable {
    public var isPlaySurfaceActive: Bool
    public var isPlayKeyWindow: Bool
    public var displaysAsleep: Bool
    public var sessionMode: ScreenSessionMode
    public var overlayBlockingInput: Bool
    public var hasPhysicalController: Bool

    public init(
        isPlaySurfaceActive: Bool = false,
        isPlayKeyWindow: Bool = false,
        displaysAsleep: Bool = false,
        sessionMode: ScreenSessionMode = .game,
        overlayBlockingInput: Bool = false,
        hasPhysicalController: Bool = false
    ) {
        self.isPlaySurfaceActive = isPlaySurfaceActive
        self.isPlayKeyWindow = isPlayKeyWindow
        self.displaysAsleep = displaysAsleep
        self.sessionMode = sessionMode
        self.overlayBlockingInput = overlayBlockingInput
        self.hasPhysicalController = hasPhysicalController
    }
}

/// Pure output plan applied atomically to `PadFeed`s and `DesktopVirtualMouseDriver`.
public struct InputOwnershipPlan: Equatable, Sendable {
    public var padFeedMode: PadFeedOwnershipMode
    public var desktopVirtualMouseEnabled: Bool
    public var hardwareKbmForwardingEnabled: Bool
    public var shouldFlushNeutralGamepad: Bool

    public init(
        padFeedMode: PadFeedOwnershipMode,
        desktopVirtualMouseEnabled: Bool,
        hardwareKbmForwardingEnabled: Bool,
        shouldFlushNeutralGamepad: Bool
    ) {
        self.padFeedMode = padFeedMode
        self.desktopVirtualMouseEnabled = desktopVirtualMouseEnabled
        self.hardwareKbmForwardingEnabled = hardwareKbmForwardingEnabled
        self.shouldFlushNeutralGamepad = shouldFlushNeutralGamepad
    }
}

/// Resolves macOS Play vs Controller Bridge input ownership deterministically.
/// Note (`ERR-UX-09`, `D-113` Tier 1): macOS Play overlays never accept Gamepad B UI dismissal;
/// opening any overlay/popover/OSK pauses `DesktopVirtualMouseDriver` and suppresses remote forwarding.
public func resolveInputOwnership(_ facts: InputOwnershipFacts) -> InputOwnershipPlan {
    if facts.displaysAsleep {
        return InputOwnershipPlan(
            padFeedMode: .suppressedForUi,
            desktopVirtualMouseEnabled: false,
            hardwareKbmForwardingEnabled: false,
            shouldFlushNeutralGamepad: true
        )
    }
    guard facts.isPlaySurfaceActive else {
        return InputOwnershipPlan(
            padFeedMode: .bridgePassThrough,
            desktopVirtualMouseEnabled: false,
            hardwareKbmForwardingEnabled: false,
            shouldFlushNeutralGamepad: false
        )
    }
    if facts.overlayBlockingInput {
        return InputOwnershipPlan(
            padFeedMode: .suppressedForUi,
            desktopVirtualMouseEnabled: false,
            hardwareKbmForwardingEnabled: false,
            shouldFlushNeutralGamepad: true
        )
    }
    let isDesktop = facts.sessionMode == .desktop
    return InputOwnershipPlan(
        padFeedMode: isDesktop ? .playDesktopVirtualMouse : .playGameWithChords,
        desktopVirtualMouseEnabled: isDesktop && facts.hasPhysicalController,
        hardwareKbmForwardingEnabled: facts.isPlayKeyWindow,
        shouldFlushNeutralGamepad: false
    )
}
