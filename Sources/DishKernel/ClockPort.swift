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
        let source = DispatchSource.makeTimerSource(queue: .main)
        let handle = DispatchTickerHandle(source: source)
        source.schedule(deadline: .now() + .milliseconds(delayMs), leeway: .milliseconds(max(1, delayMs / 10)))
        source.setEventHandler { [weak handle] in
            MainActor.assumeIsolated {
                guard let handle, !handle.isCancelled else { return }
                handle.cancel()
                action()
            }
        }
        source.resume()
        return handle
    }

    public func scheduleRepeating(
        every seconds: TimeInterval,
        _ action: @escaping @MainActor () -> Void
    ) -> any TickerHandle {
        let intervalMs = max(1, Int((max(0.001, seconds) * 1000.0).rounded()))
        let source = DispatchSource.makeTimerSource(queue: .main)
        let handle = DispatchTickerHandle(source: source)
        source.schedule(
            deadline: .now() + .milliseconds(intervalMs),
            repeating: .milliseconds(intervalMs),
            leeway: .milliseconds(max(1, intervalMs / 10))
        )
        source.setEventHandler { [weak handle] in
            MainActor.assumeIsolated {
                guard let handle, !handle.isCancelled else { return }
                action()
            }
        }
        source.resume()
        return handle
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

/// Non-isolated owner of one `DispatchSourceTimer` that cancels automatically on `deinit`
/// so dropping a `TickerHandle` without calling `cancel()` never leaks a live timer.
private final class DispatchTimerBox {
    let source: DispatchSourceTimer

    init(source: DispatchSourceTimer) {
        self.source = source
    }

    deinit {
        source.cancel()
    }
}

@MainActor
private final class DispatchTickerHandle: TickerHandle {
    private let box: DispatchTimerBox
    var isCancelled = false

    init(source: DispatchSourceTimer) {
        box = DispatchTimerBox(source: source)
    }

    func cancel() {
        guard !isCancelled else { return }
        isCancelled = true
        box.source.cancel()
    }
}
