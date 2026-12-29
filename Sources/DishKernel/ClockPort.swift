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

/// Injectable `@MainActor` timer seam replacing raw `Task.sleep` and `Timer.scheduledTimer`
/// in control-plane coordinators and overlay controllers.
@MainActor
public protocol MainActorTicker: AnyObject {
    func scheduleOnce(
        after seconds: TimeInterval,
        _ action: @escaping @MainActor () -> Void
    ) -> any TickerHandle

    func scheduleRepeating(
        every seconds: TimeInterval,
        _ action: @escaping @MainActor () -> Void
    ) -> any TickerHandle
}

/// Production `@MainActor` ticker backed by Foundation `Timer`.
@MainActor
public final class TimerTicker: MainActorTicker {

    public init() {}

    public func scheduleOnce(
        after seconds: TimeInterval,
        _ action: @escaping @MainActor () -> Void
    ) -> any TickerHandle {
        let handle = TimerTickerHandle()
        let delay = max(0.001, seconds)
        handle.timer = Self.makeTimer(interval: delay, repeats: false) { [weak handle] in
            Task { @MainActor [weak handle] in
                guard let handle, !handle.isCancelled else { return }
                handle.isCancelled = true
                handle.timer = nil
                action()
            }
        }
        return handle
    }

    public func scheduleRepeating(
        every seconds: TimeInterval,
        _ action: @escaping @MainActor () -> Void
    ) -> any TickerHandle {
        let handle = TimerTickerHandle()
        let interval = max(0.001, seconds)
        handle.timer = Self.makeTimer(interval: interval, repeats: true) { [weak handle] in
            Task { @MainActor [weak handle] in
                guard let handle, !handle.isCancelled else { return }
                action()
            }
        }
        return handle
    }

    /// Swift 6 `nonisolated` factory avoiding `@MainActor` capture on `Timer`'s `@Sendable` block.
    private nonisolated static func makeTimer(
        interval: TimeInterval,
        repeats: Bool,
        handler: @escaping @Sendable () -> Void
    ) -> Timer {
        Timer.scheduledTimer(withTimeInterval: interval, repeats: repeats) { _ in
            handler()
        }
    }
}

@MainActor
public extension MainActorTicker {
    /// Suspends the current `@MainActor` task until `seconds` elapse on this ticker
    /// or the task is cancelled (deterministic under `ManualTicker`, zero `Task.sleep`).
    func sleep(seconds: TimeInterval) async {
        guard !Task.isCancelled else { return }
        let box = TickerSleepBox()
        await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                if Task.isCancelled {
                    continuation.resume()
                    return
                }
                box.continuation = continuation
                box.handle = scheduleOnce(after: seconds) {
                    box.resume()
                }
            }
        } onCancel: {
            Task { @MainActor in
                box.resume()
            }
        }
    }
}

@MainActor
private final class TickerSleepBox {
    var continuation: CheckedContinuation<Void, Never>?
    var handle: (any TickerHandle)?

    func resume() {
        handle?.cancel()
        handle = nil
        let pending = continuation
        continuation = nil
        pending?.resume()
    }
}

@MainActor
private final class TimerTickerHandle: TickerHandle {
    var timer: Timer?
    var isCancelled = false

    func cancel() {
        isCancelled = true
        timer?.invalidate()
        timer = nil
    }
}
