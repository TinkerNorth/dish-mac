// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishKernel
import Foundation

/// Whether a controller was used inside the idle window: the hot path
/// stamps the last input, a tick reads it against the window. The clocks
/// and the ticker are injected so a test drives the tick itself.
@MainActor
final class ControllerActivitySource: StateSource<Bool> {

    static let tickSeconds: TimeInterval = 1

    private let lastInputMs: () -> Int64
    private let timeoutMs: () -> Int64
    private let now: () -> Int64
    private let ticker: any MainActorTicker
    private var timer: (any TickerHandle)?

    init(
        lastInputMs: @escaping () -> Int64,
        timeoutMs: @escaping () -> Int64,
        now: @escaping () -> Int64,
        ticker: any MainActorTicker
    ) {
        self.lastInputMs = lastInputMs
        self.timeoutMs = timeoutMs
        self.now = now
        self.ticker = ticker
        super.init(initial: controllerActive(lastInputMs: lastInputMs(), nowMs: now(), timeoutMs: timeoutMs()))
    }

    override func start() {
        startTicking()
    }

    override func stop() {
        stopTicking()
    }

    var isTicking: Bool {
        timer != nil
    }

    private func startTicking() {
        tick()
        guard timer == nil else { return }
        timer = ticker.scheduleRepeating(every: Self.tickSeconds) { [weak self] in
            self?.tick()
        }
    }

    private func stopTicking() {
        timer?.cancel()
        timer = nil
    }

    /// One evaluation of the window; equal values do not re-emit.
    func tick() {
        setState(controllerActive(lastInputMs: lastInputMs(), nowMs: now(), timeoutMs: timeoutMs()))
    }
}

/// The monotonic millisecond clock the hot path stamps with.
func uptimeMs() -> Int64 {
    Int64(DispatchTime.now().uptimeNanoseconds / 1_000_000)
}
