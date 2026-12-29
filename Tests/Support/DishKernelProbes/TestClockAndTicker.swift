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
/// synchronously when `advance(by:)` is called (0 real wall-clock waiting).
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

    private let clock: ManualClock
    private var entries: [Entry] = []

    public init(clock: ManualClock) {
        self.clock = clock
    }

    public var activeCount: Int {
        entries.filter { !$0.cancelled }.count
    }

    public func scheduleOnce(
        after seconds: TimeInterval,
        _ action: @escaping @MainActor () -> Void
    ) -> any TickerHandle {
        let entry = Entry(fireAt: clock.uptimeSeconds() + max(0, seconds), interval: nil, action: action)
        entries.append(entry)
        return entry
    }

    public func scheduleRepeating(
        after initialDelay: TimeInterval,
        every seconds: TimeInterval,
        _ action: @escaping @MainActor () -> Void
    ) -> any TickerHandle {
        let step = max(0.001, seconds)
        let entry = Entry(fireAt: clock.uptimeSeconds() + max(0, initialDelay), interval: step, action: action)
        entries.append(entry)
        return entry
    }

    /// Advances the paired `ManualClock` and fires every due timer in chronological order.
    public func advance(by seconds: TimeInterval) {
        let target = clock.uptimeSeconds() + max(0, seconds)
        while true {
            entries.removeAll(where: \.cancelled)
            guard let next = entries.filter({ $0.fireAt <= target }).min(by: { $0.fireAt < $1.fireAt }) else {
                break
            }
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
        entries.removeAll(where: \.cancelled)
    }
}
