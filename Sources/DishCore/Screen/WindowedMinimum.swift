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
    private var buffer: [Entry] = []
    private var head = 0
    private var length = 0

    public init(windowUs: UInt64 = ScreenMediaConstants.pathDelayWindowUs) {
        self.windowUs = windowUs
    }

    public static func == (lhs: WindowedMinimum, rhs: WindowedMinimum) -> Bool {
        guard lhs.windowUs == rhs.windowUs,
              lhs.hasObservation == rhs.hasObservation,
              lhs.lastRawDiff32 == rhs.lastRawDiff32,
              lhs.currentRel == rhs.currentRel,
              lhs.length == rhs.length else
        {
            return false
        }
        for offset in 0 ..< lhs.length where lhs.element(at: offset) != rhs.element(at: offset) {
            return false
        }
        return true
    }

    /// Current minimum relative delay inside the window, or nil before first observation.
    public var minimum: Int64? {
        length > 0 ? buffer[head].value : nil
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
        while length > 0, element(at: length - 1).value >= currentRel {
            length -= 1
        }
        pushBack(Entry(timeUs: arrivalUs, value: currentRel))
        guard let minVal = minimum, currentRel > minVal else {
            return 0
        }
        return UInt64(currentRel - minVal)
    }

    private mutating func prune(nowUs: UInt64) {
        while length > 0 {
            let entry = buffer[head]
            guard nowUs >= entry.timeUs, (nowUs &- entry.timeUs) > windowUs else { break }
            head = (head + 1) & (buffer.count - 1)
            length -= 1
        }
    }

    private func element(at offset: Int) -> Entry {
        buffer[(head + offset) & (buffer.count - 1)]
    }

    private mutating func pushBack(_ entry: Entry) {
        if buffer.isEmpty {
            buffer = [Entry](repeating: entry, count: 64)
            head = 0
            length = 1
            return
        }
        if length == buffer.count {
            let oldCapacity = buffer.count
            var grown = [Entry](repeating: entry, count: oldCapacity * 2)
            for idx in 0 ..< length {
                grown[idx] = buffer[(head + idx) & (oldCapacity - 1)]
            }
            buffer = grown
            head = 0
        }
        buffer[(head + length) & (buffer.count - 1)] = entry
        length += 1
    }

    public mutating func reset() {
        hasObservation = false
        lastRawDiff32 = 0
        currentRel = 0
        head = 0
        length = 0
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
