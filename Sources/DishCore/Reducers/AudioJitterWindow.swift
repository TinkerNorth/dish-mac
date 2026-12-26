// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.
//
// The receive side of a down lane (SPEAKER_AUDIO or HAPTIC_AUDIO), rule for
// rule the window the satellite and dish-android keep: a packet in order
// plays at once, so in-order audio pays no latency; a packet behind the
// playhead is late and dropped; a packet ahead waits; a frame is declared
// lost once a held packet is two or more ahead of it, and the decoder
// conceals it; after two concealed frames in a row the window resyncs to
// the oldest held packet. There are no acks and no retransmits.

import Foundation

/// What one arrival makes the lane do, in order.
public enum PlayoutEvent: Equatable, Sendable {
    /// Decode and play this packet.
    case packet(Data)
    /// This frame was lost; conceal it. The carrier is the next packet,
    /// whose in-band FEC describes the lost one, when it is already here.
    case gap(carrier: Data?)
    /// Behind the playhead: dropped, nothing to play.
    case late
}

public struct AudioJitterWindow: Equatable, Sendable {
    /// A held packet this far ahead declares the frame before it lost.
    public static let windowFrames = 2
    /// Concealed frames in a row before the window resyncs.
    public static let maxConcealFrames = 2
    /// One arrival never floods the decoder.
    public static let maxEventsPerPush = 6

    private struct Slot: Equatable, Sendable {
        var occupied = false
        var seq: UInt16 = 0
        var opus = Data()
    }

    private static let slotCount = 8

    /// The next sequence number to play; nil until the first packet.
    public private(set) var next: UInt16?
    private var slots: [Slot] = Array(repeating: Slot(), count: AudioJitterWindow.slotCount)
    private var heldCount = 0
    public private(set) var consecutiveGaps = 0
    public private(set) var played = 0
    public private(set) var concealed = 0
    public private(set) var lateDrops = 0

    public init() {}

    /// Held out-of-order packets indexed by sequence number (for tests/inspection).
    public var held: [UInt16: Data] {
        var out: [UInt16: Data] = [:]
        out.reserveCapacity(heldCount)
        for slot in slots where slot.occupied {
            out[slot.seq] = slot.opus
        }
        return out
    }

    public mutating func push(_ frame: AudioFrame) -> [PlayoutEvent] {
        var events: [PlayoutEvent] = []
        events.reserveCapacity(Self.maxEventsPerPush)
        push(frame) { events.append($0) }
        return events
    }

    /// Zero-allocation hot-path entry point delivering events directly to `emit`.
    public mutating func push(_ frame: AudioFrame, emit: (PlayoutEvent) -> Void) {
        guard let playhead = next else {
            next = frame.seq &+ 1
            played += 1
            emit(.packet(frame.opus))
            return
        }
        let delta = Self.distance(from: playhead, to: frame.seq)
        guard delta >= 0 else {
            lateDrops += 1
            emit(.late)
            return
        }
        // Fast path: in-order packet with empty reorder buffer incurs zero slot work.
        if delta == 0, heldCount == 0 {
            next = playhead &+ 1
            played += 1
            consecutiveGaps = 0
            emit(.packet(frame.opus))
            return
        }
        storeHeld(seq: frame.seq, opus: frame.opus)
        drain(emit: emit)
    }

    /// A new session's lane starts fresh.
    public mutating func reset() {
        self = AudioJitterWindow()
    }

    /// Everything playable now: the packet at the playhead, then the frames
    /// a far-ahead packet proves lost, then the resync when too many were.
    private mutating func drain(emit: (PlayoutEvent) -> Void) {
        var emitted = 0
        while emitted < Self.maxEventsPerPush, let playhead = next {
            if let opus = takeHeld(seq: playhead) {
                emit(.packet(opus))
                emitted += 1
                next = playhead &+ 1
                played += 1
                consecutiveGaps = 0
                continue
            }
            guard let farthest = farthestDistance(from: playhead), farthest >= Self.windowFrames else { break }
            if consecutiveGaps >= Self.maxConcealFrames {
                next = nearestSeq(from: playhead)
                consecutiveGaps = 0
                continue
            }
            emit(.gap(carrier: peekHeld(seq: playhead &+ 1)))
            emitted += 1
            next = playhead &+ 1
            consecutiveGaps += 1
            concealed += 1
        }
    }

    private mutating func storeHeld(seq: UInt16, opus: Data) {
        for idx in 0 ..< Self.slotCount where slots[idx].occupied && slots[idx].seq == seq {
            slots[idx].opus = opus
            return
        }
        for idx in 0 ..< Self.slotCount where !slots[idx].occupied {
            slots[idx].occupied = true
            slots[idx].seq = seq
            slots[idx].opus = opus
            heldCount += 1
            return
        }
        // Table full: replace the oldest (closest behind/earliest) entry.
        if let playhead = next, let victim = oldestSlotIndex(from: playhead) {
            slots[victim].seq = seq
            slots[victim].opus = opus
        }
    }

    private mutating func takeHeld(seq: UInt16) -> Data? {
        guard heldCount > 0 else { return nil }
        for idx in 0 ..< Self.slotCount where slots[idx].occupied && slots[idx].seq == seq {
            let opus = slots[idx].opus
            slots[idx].occupied = false
            slots[idx].opus = Data()
            heldCount -= 1
            return opus
        }
        return nil
    }

    private func peekHeld(seq: UInt16) -> Data? {
        guard heldCount > 0 else { return nil }
        for idx in 0 ..< Self.slotCount where slots[idx].occupied && slots[idx].seq == seq {
            return slots[idx].opus
        }
        return nil
    }

    private func farthestDistance(from playhead: UInt16) -> Int? {
        guard heldCount > 0 else { return nil }
        var best: Int?
        for idx in 0 ..< Self.slotCount where slots[idx].occupied {
            let dist = Self.distance(from: playhead, to: slots[idx].seq)
            if best == nil || dist > (best ?? 0) {
                best = dist
            }
        }
        return best
    }

    private func nearestSeq(from playhead: UInt16) -> UInt16? {
        guard heldCount > 0 else { return nil }
        var bestSeq: UInt16?
        var bestDist = Int.max
        for idx in 0 ..< Self.slotCount where slots[idx].occupied {
            let dist = Self.distance(from: playhead, to: slots[idx].seq)
            if dist < bestDist {
                bestDist = dist
                bestSeq = slots[idx].seq
            }
        }
        return bestSeq
    }

    private func oldestSlotIndex(from playhead: UInt16) -> Int? {
        var bestIdx: Int?
        var bestDist = Int.max
        for idx in 0 ..< Self.slotCount where slots[idx].occupied {
            let dist = Self.distance(from: playhead, to: slots[idx].seq)
            if dist < bestDist {
                bestDist = dist
                bestIdx = idx
            }
        }
        return bestIdx
    }

    /// Signed distance on the wrapping u16 ring: negative is behind.
    static func distance(from base: UInt16, to seq: UInt16) -> Int {
        Int(Int16(bitPattern: seq &- base))
    }
}
