// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.
//
// Stream clock synchronization from PING/PONG exchanges (keeping the shortest
// round trip) and capture-to-display latency readout.

import Foundation

/// Tracks host↔client stream clock offset from PING/PONG pairs.
public struct StreamClock: Equatable, Sendable {
    public private(set) var bestRttUs: UInt64?
    /// Latest measured net RTT in microseconds (updated on every valid PONG).
    public private(set) var lastRttUs: UInt64?
    /// `hostUs - clientUs` estimated from the shortest-RTT PING/PONG exchange.
    public private(set) var clockOffsetUs: Int64?

    public init() {}

    /// Incorporate one `PONG` received at `receivedAtUs` on the client's steady stream clock.
    @discardableResult
    public mutating func recordPong(_ pong: ScreenPongPacket, receivedAtUs: UInt64) -> Bool {
        guard receivedAtUs >= pong.clientTimeUs else { return false }
        let grossRtt = receivedAtUs &- pong.clientTimeUs
        let hostHold = pong.hostSendUs >= pong.hostReceiveUs ? (pong.hostSendUs &- pong.hostReceiveUs) : 0
        let netRtt = grossRtt >= hostHold ? (grossRtt &- hostHold) : grossRtt
        lastRttUs = netRtt
        if let best = bestRttUs, netRtt > best {
            return false
        }
        bestRttUs = netRtt
        let leg1 = Int64(bitPattern: pong.hostReceiveUs &- pong.clientTimeUs)
        let leg2 = Int64(bitPattern: pong.hostSendUs &- receivedAtUs)
        clockOffsetUs = (leg1 / 2) + (leg2 / 2) + ((leg1 % 2 + leg2 % 2) / 2)
        return true
    }

    /// Estimate end-to-end capture-to-display latency in milliseconds for a frame
    /// displayed at `displayedAtUs` on the client's stream clock.
    public func estimatedLatencyMs(
        sendTimeUs: UInt32,
        captureAgeUs: UInt32,
        displayedAtUs: UInt64
    ) -> Int? {
        guard let offset = clockOffsetUs else { return nil }
        let hostDisplay64 = UInt64(bitPattern: Int64(bitPattern: displayedAtUs) &+ offset)
        let hostDisplay32 = UInt32(truncatingIfNeeded: hostDisplay64)
        let captureTime32 = sendTimeUs &- captureAgeUs
        let deltaSigned = Int32(bitPattern: hostDisplay32 &- captureTime32)
        guard deltaSigned >= 0 else { return 0 }
        return Int((Int64(deltaSigned) + 500) / 1000)
    }

    public mutating func reset() {
        bestRttUs = nil
        lastRttUs = nil
        clockOffsetUs = nil
    }
}
