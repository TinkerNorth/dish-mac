// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.
//
// Viewer-side decoder backpressure (`BEHIND` flag + `decode10us` rolling mean)
// and Rule 7 2-second decoder stall detection
// (satellite/docs/contract.md §A viewer that is behind).

import Foundation

/// Event emitted when `DecoderLoad` crosses a reporting edge or stalls.
public enum DecoderLoadEvent: Equatable, Sendable {
    case none
    case behindChanged(Bool)
    case stalled
}

/// Pure tracker for decoder queue depth, `BEHIND` hysteresis, `decode10us`,
/// 100 ms hold-depth guess ceiling, and 2-second stall watchdog (Rule 7).
public struct DecoderLoad: Equatable, Sendable {
    private struct DecodeSample: Equatable, Sendable {
        let timeUs: UInt64
        let durationUs: UInt64
    }

    public private(set) var inFlight = 0
    public private(set) var hasOutput = false
    public private(set) var minHold = 0
    public private(set) var minHoldIsGuess = false
    public private(set) var isBehind = false

    private var preGuessMinHold: Int?
    private var submittedSinceLastOutput = false
    private var behindSinceUs: UInt64 = 0
    private var lastOutputTimeUs: UInt64 = 0
    private var prevOutputHadWaiting = false
    private var stallClockStartUs: UInt64?
    private var samples: [DecodeSample] = []

    public init() {}

    /// Frames waiting beyond what this decoder holds when keeping up.
    public var waiting: Int {
        hasOutput ? max(0, inFlight - minHold) : 0
    }

    /// Record one frame handed to the decoder at `nowUs`.
    @discardableResult
    public mutating func onSubmit(nowUs: UInt64) -> DecoderLoadEvent {
        if stallClockStartUs == nil {
            stallClockStartUs = nowUs
        }
        inFlight += 1
        submittedSinceLastOutput = true
        if hasOutput, !isBehind, waiting >= 4 {
            isBehind = true
            behindSinceUs = nowUs
            return .behindChanged(true)
        }
        return .none
    }

    /// Record one picture leaving the decoder at `nowUs`.
    @discardableResult
    public mutating func onOutput(nowUs: UInt64) -> DecoderLoadEvent {
        if inFlight > 0 {
            inFlight -= 1
        }
        stallClockStartUs = inFlight > 0 ? nowUs : nil
        if !hasOutput {
            hasOutput = true
            minHold = inFlight
            minHoldIsGuess = false
            preGuessMinHold = nil
        } else {
            if minHoldIsGuess, !submittedSinceLastOutput {
                // Output returned while nothing new entered: it was slow, not holding back.
                minHold = min(preGuessMinHold ?? inFlight, inFlight)
                minHoldIsGuess = false
                preGuessMinHold = nil
            } else if inFlight < minHold {
                minHold = inFlight
                minHoldIsGuess = false
                preGuessMinHold = nil
            }
            if prevOutputHadWaiting, nowUs >= lastOutputTimeUs {
                samples.append(DecodeSample(timeUs: nowUs, durationUs: nowUs &- lastOutputTimeUs))
                if samples.count > 4 {
                    samples.removeFirst(samples.count - 4)
                }
            }
        }
        let currentWaiting = max(0, inFlight - minHold)
        prevOutputHadWaiting = currentWaiting > 0
        lastOutputTimeUs = nowUs
        submittedSinceLastOutput = false
        if !isBehind, currentWaiting >= 2 {
            isBehind = true
            behindSinceUs = nowUs
            return .behindChanged(true)
        }
        if isBehind, currentWaiting <= 1 {
            isBehind = false
            return .behindChanged(false)
        }
        return .none
    }

    /// Advance timers at `nowUs`: enforces the 100 ms BEHIND guess ceiling
    /// and Rule 7's 2-second decoder stall watchdog.
    @discardableResult
    public mutating func tick(nowUs: UInt64) -> DecoderLoadEvent {
        if inFlight > 0,
           let start = stallClockStartUs,
           nowUs >= start,
           (nowUs &- start) >= ScreenMediaConstants.decoderStallThresholdUs
        {
            return .stalled
        }
        if isBehind {
            let silenceAnchor = max(behindSinceUs, lastOutputTimeUs)
            if nowUs >= silenceAnchor, (nowUs &- silenceAnchor) >= ScreenMediaConstants.behindGuessTimeoutUs {
                preGuessMinHold = minHold
                minHold = inFlight
                minHoldIsGuess = true
                submittedSinceLastOutput = false
                isBehind = false
                return .behindChanged(false)
            }
        }
        return .none
    }

    /// Mean of up to the last 4 back-to-back decode intervals in units of 10 µs,
    /// expiring entries older than 2 s. Zero when none are current.
    public mutating func decode10us(nowUs: UInt64) -> UInt16 {
        samples.removeAll { nowUs >= $0.timeUs && (nowUs &- $0.timeUs) > ScreenMediaConstants.decodeSampleExpiryUs }
        guard !samples.isEmpty else { return 0 }
        let total = samples.reduce(UInt64(0)) { $0 &+ $1.durationUs }
        let meanUs = total / UInt64(samples.count)
        let units = (meanUs &+ 5) / 10
        return UInt16(min(units, UInt64(UInt16.max)))
    }

    /// Reset all state on decoder restart.
    public mutating func reset() {
        self = DecoderLoad()
    }
}
