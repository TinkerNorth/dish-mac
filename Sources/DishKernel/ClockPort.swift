// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Foundation

/// Injectable wall & monotonic clock seam so coordinators never call raw `Date()`
/// or `CACurrentMediaTime()` directly and can run deterministic sub-millisecond tests.
public protocol ClockPort: Sendable {
    func now() -> Date
    func uptimeSeconds() -> Double
}

/// Production clock backed by `Date()` and `ProcessInfo.processInfo.systemUptime`.
public struct SystemClock: ClockPort, Sendable {
    public init() {}

    public func now() -> Date {
        Date()
    }

    public func uptimeSeconds() -> Double {
        ProcessInfo.processInfo.systemUptime
    }
}

/// Cancellable handle returned by `MainActorTicker`.
@MainActor
public protocol TickerHandle: AnyObject {
    func cancel()
}

/// Injectable `@MainActor` timer seam replacing raw `Task.sleep`, `Timer.scheduledTimer`,
/// and ad-hoc `DispatchSourceTimer`s across control-plane coordinators and pollers.
@MainActor
public protocol MainActorTicker: AnyObject {
    func scheduleOnce(
        after seconds: TimeInterval,
        _ action: @escaping @MainActor () -> Void
    ) -> any TickerHandle

    func scheduleRepeating(
        after initialDelay: TimeInterval,
        every seconds: TimeInterval,
        _ action: @escaping @MainActor () -> Void
    ) -> any TickerHandle

    /// Suspends until `seconds` elapse on this ticker, or the task is cancelled.
    func sleep(seconds: TimeInterval) async
}

@MainActor
public extension MainActorTicker {
    func scheduleRepeating(
        every seconds: TimeInterval,
        _ action: @escaping @MainActor () -> Void
    ) -> any TickerHandle {
        scheduleRepeating(after: seconds, every: seconds, action)
    }
}

/// Production `@MainActor` ticker backed by `DispatchSourceTimer` on `.main`.
/// Dropping a returned handle without calling `cancel()` still cancels the timer on `deinit`.
@MainActor
public final class TimerTicker: MainActorTicker {

    public init() {}

    public func scheduleOnce(
        after seconds: TimeInterval,
        _ action: @escaping @MainActor () -> Void
    ) -> any TickerHandle {
        let delayMs = max(1, Int((max(0.001, seconds) * 1000.0).rounded()))
        return makeTimer(firstMs: delayMs, repeatingMs: nil, leewayMs: oneShotLeewayMs(delayMs: delayMs), action: action)
    }

    public func scheduleRepeating(
        after initialDelay: TimeInterval,
        every seconds: TimeInterval,
        _ action: @escaping @MainActor () -> Void
    ) -> any TickerHandle {
        let firstMs = max(0, Int((max(0, initialDelay) * 1000.0).rounded()))
        let intervalMs = max(1, Int((max(0.001, seconds) * 1000.0).rounded()))
        return makeTimer(firstMs: firstMs, repeatingMs: intervalMs, leewayMs: max(1, intervalMs / 10), action: action)
    }

    public func sleep(seconds: TimeInterval) async {
        try? await ContinuousClock().sleep(for: .seconds(max(0, seconds)))
    }

    private func makeTimer(
        firstMs: Int,
        repeatingMs: Int?,
        leewayMs: Int,
        action: @escaping @MainActor () -> Void
    ) -> any TickerHandle {
        let source = DispatchSource.makeTimerSource(queue: .main)
        let handle = DispatchTickerHandle(source: source)
        if let repeatingMs {
            source.schedule(
                deadline: .now() + .milliseconds(firstMs),
                repeating: .milliseconds(repeatingMs),
                leeway: .milliseconds(leewayMs)
            )
        } else {
            source.schedule(deadline: .now() + .milliseconds(firstMs), leeway: .milliseconds(leewayMs))
        }
        source.setEventHandler { [weak handle] in
            MainActor.assumeIsolated {
                guard let handle, !handle.isCancelled else { return }
                if repeatingMs == nil {
                    handle.cancel()
                }
                action()
            }
        }
        source.resume()
        return handle
    }
}

/// How late a one-shot may fire: a tenth of its delay, but 50 ms at most, so the microphone meter's
/// 8 s and the Escape hold's 1.2 s end when the person expects.
func oneShotLeewayMs(delayMs: Int) -> Int {
    min(50, max(1, delayMs / 10))
}

@MainActor
private final class DispatchTickerHandle: TickerHandle {
    private nonisolated let source: DispatchSourceTimer
    var isCancelled = false

    init(source: DispatchSourceTimer) {
        self.source = source
    }

    deinit {
        source.cancel()
    }

    func cancel() {
        guard !isCancelled else { return }
        isCancelled = true
        source.cancel()
    }
}
