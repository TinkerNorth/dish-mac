// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Combine
import Foundation

/// The host-app events the engine reacts to, as publishers, so the engine
/// never imports AppKit: the app builds them from `NSWorkspace`, tests drive
/// them with subjects. Losing focus (`didResignActive`) never releases held
/// controller input — it only tells the screen coordinator when Dish's main
/// window is out of view for background sound toasts and pending tile presses.
package struct LifecycleSignals {
    /// The machine is about to sleep: held buttons are released on the host,
    /// every session is closed the graceful way, and the lid is read.
    package let willSleep: AnyPublisher<Void, Never>
    /// The machine woke: sockets may be dead and the network another, so the
    /// sessions reopen now rather than waiting out the backoff curve, and the
    /// LAN is scanned again.
    package let didWake: AnyPublisher<Void, Never>
    /// The app is about to quit: what Dish changed on a pad is given back
    /// while the process still runs.
    package let willTerminate: AnyPublisher<Void, Never>
    package let didHide: AnyPublisher<Void, Never>
    package let didUnhide: AnyPublisher<Void, Never>
    package let didBecomeActive: AnyPublisher<Void, Never>
    package let didResignActive: AnyPublisher<Void, Never>
    package let didMiniaturize: AnyPublisher<Void, Never>
    package let didDeminiaturize: AnyPublisher<Void, Never>
    package let screensDidSleep: AnyPublisher<Void, Never>
    package let screensDidWake: AnyPublisher<Void, Never>

    package init(
        willSleep: AnyPublisher<Void, Never>,
        didWake: AnyPublisher<Void, Never>,
        willTerminate: AnyPublisher<Void, Never> = Empty().eraseToAnyPublisher(),
        didHide: AnyPublisher<Void, Never> = Empty().eraseToAnyPublisher(),
        didUnhide: AnyPublisher<Void, Never> = Empty().eraseToAnyPublisher(),
        didBecomeActive: AnyPublisher<Void, Never> = Empty().eraseToAnyPublisher(),
        didResignActive: AnyPublisher<Void, Never> = Empty().eraseToAnyPublisher(),
        didMiniaturize: AnyPublisher<Void, Never> = Empty().eraseToAnyPublisher(),
        didDeminiaturize: AnyPublisher<Void, Never> = Empty().eraseToAnyPublisher(),
        screensDidSleep: AnyPublisher<Void, Never> = Empty().eraseToAnyPublisher(),
        screensDidWake: AnyPublisher<Void, Never> = Empty().eraseToAnyPublisher()
    ) {
        self.willSleep = willSleep
        self.didWake = didWake
        self.willTerminate = willTerminate
        self.didHide = didHide
        self.didUnhide = didUnhide
        self.didBecomeActive = didBecomeActive
        self.didResignActive = didResignActive
        self.didMiniaturize = didMiniaturize
        self.didDeminiaturize = didDeminiaturize
        self.screensDidSleep = screensDidSleep
        self.screensDidWake = screensDidWake
    }

    /// Signals that never fire, for an engine with no host app.
    package static var none: LifecycleSignals {
        LifecycleSignals(
            willSleep: Empty().eraseToAnyPublisher(),
            didWake: Empty().eraseToAnyPublisher()
        )
    }
}
