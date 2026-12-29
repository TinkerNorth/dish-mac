// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.
//
// Pure macOS multi-window, Spaces occlusion, and system/display sleep policy
// (arch/03 Phase 0, APP-EDGE-26..29). Decouples the Main window from the Play
// window so closing Main never freezes Play telemetry, rendering, or toasts.

import Foundation

/// Authoritative macOS window & display visibility state.
public struct AppLifecycleState: Equatable, Sendable {
    public var appActive: Bool
    public var appHidden: Bool
    public var systemAsleep: Bool
    public var displaysAsleep: Bool
    public var mainWindowVisible: Bool
    public var mainWindowMiniaturized: Bool
    public var playWindowOpen: Bool
    public var playWindowVisible: Bool
    public var playWindowMiniaturized: Bool
    public var playWindowOccluded: Bool

    public init(
        appActive: Bool = true,
        appHidden: Bool = false,
        systemAsleep: Bool = false,
        displaysAsleep: Bool = false,
        mainWindowVisible: Bool = true,
        mainWindowMiniaturized: Bool = false,
        playWindowOpen: Bool = false,
        playWindowVisible: Bool = false,
        playWindowMiniaturized: Bool = false,
        playWindowOccluded: Bool = false
    ) {
        self.appActive = appActive
        self.appHidden = appHidden
        self.systemAsleep = systemAsleep
        self.displaysAsleep = displaysAsleep
        self.mainWindowVisible = mainWindowVisible
        self.mainWindowMiniaturized = mainWindowMiniaturized
        self.playWindowOpen = playWindowOpen
        self.playWindowVisible = playWindowVisible
        self.playWindowMiniaturized = playWindowMiniaturized
        self.playWindowOccluded = playWindowOccluded
    }

    /// True while the Main Dish window is on screen and unobscured by sleep/hide.
    public var isMainWindowLive: Bool {
        mainWindowVisible && !mainWindowMiniaturized && !appHidden && !systemAsleep && !displaysAsleep
    }

    /// True while the Play window is open, visible, un-miniaturized, un-occluded across Spaces, and awake.
    public var isPlayWindowLive: Bool {
        playWindowOpen
            && playWindowVisible
            && !playWindowMiniaturized
            && !playWindowOccluded
            && !appHidden
            && !systemAsleep
            && !displaysAsleep
    }

    /// Closing Main while Play is open keeps animations, telemetry, and toasts LIVE (`APP-EDGE-26`).
    public var isAnyWindowLive: Bool {
        isMainWindowLive || isPlayWindowLive
    }

    /// Pause Metal rendering whenever the Play window is hidden, miniaturized, occluded on another Space, or displays sleep.
    public var shouldPauseMetalRender: Bool {
        !isPlayWindowLive
    }

    /// Hold display-wake `IOPMAssertion` strictly while the Play window is actively visible (`APP-EDGE-27`).
    public var shouldHoldDisplayWake: Bool {
        isPlayWindowLive
    }

    /// Background LAN discovery / main-page ticks run only when the Main window is live.
    public var shouldAllowForegroundDiscovery: Bool {
        isMainWindowLive
    }
}
