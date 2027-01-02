// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import Foundation

// MARK: - Heartbeat Latency Tracking

extension SatelliteClient {

    func latencySnapshot() -> (p50OneWayMs: Double?, samples: Int) {
        latencyLock.withLock { window in
            pairPendingAck(into: &window)
            return (window.p50OneWayMs(), window.sampleCount)
        }
    }

    /// The round trips the Diagnostics window shows.
    func latencySummary() -> LatencySummary {
        latencyLock.withLock { window in
            pairPendingAck(into: &window)
            return window.summary()
        }
    }

    /// Stamp the single-in-flight ping clock (heartbeat timer).
    func armLatencyPing(nowMs: Int64) {
        latencyLock.withLock { window in
            pairPendingAck(into: &window)
            window.armPing(nowMs: nowMs)
        }
    }

    /// An arriving heartbeat ack (receive queue): pairs lazily with the in-flight ping.
    func recordLatencyAck(nowMs: Int64) {
        _ = atomics.pendingAckMs.compareExchange(expected: 0, desired: max(nowMs, 1))
    }

    private func pairPendingAck(into window: inout LatencyWindow) {
        let ackMs = atomics.pendingAckMs.exchange(0)
        if ackMs != 0 {
            window.ackReceived(nowMs: ackMs)
        }
    }

    /// Monotonic milliseconds for the latency clock (never 0 in practice).
    static func monotonicNowMs() -> Int64 {
        Int64(DispatchTime.now().uptimeNanoseconds / 1_000_000)
    }
}
