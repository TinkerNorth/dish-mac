// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishKernel
import Foundation

/// Deterministic test clock whose wall time and monotonic uptime advance strictly on demand.
public final class ManualClock: ClockPort, @unchecked Sendable {
    private let lock = NSLock()
    private var currentDate: Date
    private var currentUptime: Double

    public init(now: Date = Date(timeIntervalSince1970: 1_700_000_000), uptime: Double = 100.0) {
        currentDate = now
        currentUptime = uptime
    }

    public func now() -> Date {
        lock.lock()
        defer { lock.unlock() }
        return currentDate
    }

    public func uptimeSeconds() -> Double {
        lock.lock()
        defer { lock.unlock() }
        return currentUptime
    }

    public func advance(by seconds: TimeInterval) {
        lock.lock()
        currentDate = currentDate.addingTimeInterval(seconds)
        currentUptime += seconds
        lock.unlock()
    }
}

/// Deterministic `@MainActor` test ticker executing scheduled one-shot and repeating callbacks
/// synchronously when `advance(by:)` is called (0 real wall-clock waiting). It keeps the real
/// ticker's contract: a handle nobody holds is a timer that never fires.
@MainActor
public final class ManualTicker: MainActorTicker {

    private final class Entry: TickerHandle {
        var fireAt: Double
        let interval: Double?
        var cancelled = false
        let action: @MainActor () -> Void

        init(fireAt: Double, interval: Double?, action: @escaping @MainActor () -> Void) {
            self.fireAt = fireAt
            self.interval = interval
            self.action = action
        }

        func cancel() {
            cancelled = true
        }
    }

    private struct Scheduled {
        weak var entry: Entry?
    }

    /// One `sleep`, ended once: by the entry that reaches its time or by its task's cancellation.
    @MainActor
    private final class Sleeper {
        private var continuation: CheckedContinuation<Void, Never>?
        private var timer: (any TickerHandle)?

        func park(_ continuation: CheckedContinuation<Void, Never>, until timer: any TickerHandle) {
            self.continuation = continuation
            self.timer = timer
        }

        func wake() {
            timer?.cancel()
            timer = nil
            continuation?.resume()
            continuation = nil
        }
    }

    /// Decimal steps add up to a hair less than their sum.
    private static let roundingSeconds = 1e-6

    private let clock: ManualClock
    private var scheduled: [Scheduled] = []

    public init(clock: ManualClock = ManualClock()) {
        self.clock = clock
    }

    public var activeCount: Int {
        entries.count
    }

    private var entries: [Entry] {
        scheduled.compactMap(\.entry).filter { !$0.cancelled }
    }

    public func scheduleOnce(
        after seconds: TimeInterval,
        _ action: @escaping @MainActor () -> Void
    ) -> any TickerHandle {
        schedule(Entry(fireAt: clock.uptimeSeconds() + max(0, seconds), interval: nil, action: action))
    }

    public func scheduleRepeating(
        after initialDelay: TimeInterval,
        every seconds: TimeInterval,
        _ action: @escaping @MainActor () -> Void
    ) -> any TickerHandle {
        let step = max(0.001, seconds)
        return schedule(Entry(fireAt: clock.uptimeSeconds() + max(0, initialDelay), interval: step, action: action))
    }

    /// Wakes when `advance(by:)` reaches its time; the task then runs on the main actor's next turn.
    public func sleep(seconds: TimeInterval) async {
        let sleeper = Sleeper()
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                sleeper.park(continuation, until: scheduleOnce(after: seconds) { sleeper.wake() })
            }
        } onCancel: {
            Task { @MainActor in sleeper.wake() }
        }
    }

    private func schedule(_ entry: Entry) -> any TickerHandle {
        scheduled.append(Scheduled(entry: entry))
        return entry
    }

    /// Advances the paired `ManualClock` and fires every due timer in chronological order.
    public func advance(by seconds: TimeInterval) {
        let target = clock.uptimeSeconds() + max(0, seconds)
        while let next = entries.filter({ $0.fireAt <= target + Self.roundingSeconds }).min(by: { $0.fireAt < $1.fireAt }) {
            let delta = next.fireAt - clock.uptimeSeconds()
            if delta > 0 {
                clock.advance(by: delta)
            }
            if let repeatInterval = next.interval {
                next.fireAt += repeatInterval
            } else {
                next.cancelled = true
            }
            next.action()
        }
        let remainder = target - clock.uptimeSeconds()
        if remainder > 0 {
            clock.advance(by: remainder)
        }
        scheduled.removeAll { $0.entry?.cancelled ?? true }
    }
}
