// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.
//
// 10-second sliding minimum of `(arrivalUs - sendTimeUs)` for protocol-6 M8
// late-datagram detection, with wrap-safe 32-bit difference tracking
// (satellite/docs/contract.md §A path that is behind).

import Foundation

/// Sliding-window minimum over 10 s of `(arrivalUs - sendTimeUs)` differences.
public struct WindowedMinimum: Equatable, Sendable {
    private struct Entry: Equatable, Sendable {
        let timeUs: UInt64
        let value: Int64
    }

    public let windowUs: UInt64
    private var hasObservation = false
    private var lastRawDiff32: UInt32 = 0
    private var currentRel: Int64 = 0
    private var deque: [Entry] = []

    public init(windowUs: UInt64 = ScreenMediaConstants.pathDelayWindowUs) {
        self.windowUs = windowUs
    }

    /// Current minimum relative delay inside the window, or nil before first observation.
    public var minimum: Int64? {
        deque.first?.value
    }

    /// Observe one datagram's arrival time (`arrivalUs`) and wire `sendTimeUs`,
    /// returning how many microseconds late this datagram is over the 10 s minimum.
    @discardableResult
    public mutating func observe(arrivalUs: UInt64, sendTimeUs: UInt32) -> UInt64 {
        let arrival32 = UInt32(truncatingIfNeeded: arrivalUs)
        let rawDiff32 = arrival32 &- sendTimeUs
        if !hasObservation {
            hasObservation = true
            lastRawDiff32 = rawDiff32
            currentRel = 0
        } else {
            let step = Int64(Int32(bitPattern: rawDiff32 &- lastRawDiff32))
            lastRawDiff32 = rawDiff32
            currentRel += step
        }
        prune(nowUs: arrivalUs)
        while let tail = deque.last, tail.value >= currentRel {
            deque.removeLast()
        }
        deque.append(Entry(timeUs: arrivalUs, value: currentRel))
        guard let minVal = deque.first?.value, currentRel > minVal else {
            return 0
        }
        return UInt64(currentRel - minVal)
    }

    private mutating func prune(nowUs: UInt64) {
        while let head = deque.first, nowUs >= head.timeUs, (nowUs &- head.timeUs) > windowUs {
            deque.removeFirst()
        }
    }

    public mutating func reset() {
        hasObservation = false
        lastRawDiff32 = 0
        currentRel = 0
        deque.removeAll()
    }
}

/// Evaluates the M8 "A path that is behind" immediate-report triggers.
public struct PathBehindTracker: Equatable, Sendable {
    public private(set) var window = WindowedMinimum()
    public private(set) var isPathBehind = false
    private var lastReportUs: UInt64 = 0

    public init() {}

    /// Observe one datagram on a stream carrying video; returns true when an
    /// immediate `REPORT` should leave right now.
    public mutating func observeDatagram(
        arrivalUs: UInt64,
        sendTimeUs: UInt32,
        frameIntervalUs: UInt64
    ) -> Bool {
        let lateByUs = window.observe(arrivalUs: arrivalUs, sendTimeUs: sendTimeUs)
        let late = lateByUs > frameIntervalUs && lateByUs > ScreenMediaConstants.pathBehindMinDelayUs
        if late {
            if !isPathBehind {
                isPathBehind = true
                return true
            }
            if arrivalUs >= lastReportUs, (arrivalUs &- lastReportUs) >= frameIntervalUs {
                return true
            }
            return false
        }
        if isPathBehind {
            isPathBehind = false
            return true
        }
        return false
    }

    /// Record that a `REPORT` was sent at `nowUs`.
    public mutating func noteReportSent(atUs nowUs: UInt64) {
        lastReportUs = nowUs
    }

    public mutating func reset() {
        window.reset()
        isPathBehind = false
        lastReportUs = 0
    }
}
