// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.
//
// Protocol seam for macOS Now Playing & Media Remote control integration
// while holding PC sound alone in the background (D-91, D-94):
// - Active ONLY while holding PC sound alone (never while the Play window is
//   open here, and never for controller-only sessions).
// - Publishes `"PC sound"` by `"Dish"` (never the PC's name).
// - Pause/Stop writes `{"audio":"none"}` and leaves paused; Play writes
//   `{"audio":"self"}`.

import Foundation

/// Playback state published to macOS Control Center / Now Playing.
package enum ScreenNowPlayingState: Equatable, Sendable {
    case inactive
    case playing(title: String)
    case paused(title: String)
}

/// Testable seam around `MPNowPlayingInfoCenter` and `MPRemoteCommandCenter`.
@MainActor
package protocol ScreenNowPlayingGateway: AnyObject {
    func update(
        state: ScreenNowPlayingState,
        onPlay: @escaping @MainActor () -> Void,
        onPause: @escaping @MainActor () -> Void
    )
}

/// Default no-op gateway used by engine unit tests when no host app is attached.
@MainActor
package final class NoopScreenNowPlayingGateway: ScreenNowPlayingGateway {
    package init() {}

    package func update(
        state _: ScreenNowPlayingState,
        onPlay _: @escaping @MainActor () -> Void,
        onPause _: @escaping @MainActor () -> Void
    ) {}
}
