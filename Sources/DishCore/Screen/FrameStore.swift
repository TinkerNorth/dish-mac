// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.
//
// Protocol-6 video frame reassembly, RS block recovery, decode-order emission,
// late-frame gap detection, timing ring, and ackFrame/ackMask tracking
// (satellite/docs/contract.md §What a viewer does with frames).
//
// Hot-path layout: incoming data shards write in place into a single flat
// contiguous `Data` slab per frame with zero CoW cloning (detached via
// `frames.removeValue(forKey:)`) and skip `ShardRebuild` completely on the
// 0%-loss fast path.

import Foundation

/// A complete, decodable video frame ready to hand straight to the decoder.
public struct ReadyVideoFrame: Equatable, Sendable {
    public let frame: UInt32
    public let refFrame: UInt32
    public let isKeyframe: Bool
    public let isHdr10: Bool
    public let data: Data
    public let firstArrivalUs: UInt64
    public let completeArrivalUs: UInt64
    public let sendTimeUs: UInt32
    public let captureAgeUs: UInt32
    public let capture10us: UInt16
    public let encode10us: UInt16

    public init(
        frame: UInt32,
        refFrame: UInt32,
        isKeyframe: Bool,
        isHdr10: Bool = false,
        data: Data,
        firstArrivalUs: UInt64,
        completeArrivalUs: UInt64,
        sendTimeUs: UInt32,
        captureAgeUs: UInt32,
        capture10us: UInt16 = 0,
        encode10us: UInt16 = 0
    ) {
        self.frame = frame
        self.refFrame = refFrame
        self.isKeyframe = isKeyframe
        self.isHdr10 = isHdr10
        self.data = data
        self.firstArrivalUs = firstArrivalUs
        self.completeArrivalUs = completeArrivalUs
        self.sendTimeUs = sendTimeUs
        self.captureAgeUs = captureAgeUs
        self.capture10us = capture10us
        self.encode10us = encode10us
    }
}

/// Oldest incomplete or unseen late frame to announce in a `REPORT` GAP tail.
public struct FrameGapReport: Equatable, Sendable {
    public let gapFrame: UInt32
    /// One byte per block (0..32); empty means zero datagrams of `gapFrame` arrived.
    public let needed: [UInt8]

    public init(gapFrame: UInt32, needed: [UInt8]) {
        self.gapFrame = gapFrame
        self.needed = needed
    }
}

/// Outcome of feeding one `VIDEO` datagram or `IDLE` notice into `FrameStore`.
public struct FrameStoreStep: Equatable, Sendable {
    public var readyFrames: [ReadyVideoFrame]
    public var completedCount: Int
    public var newlyLateGap: FrameGapReport?

    public init(readyFrames: [ReadyVideoFrame] = [], completedCount: Int = 0, newlyLateGap: FrameGapReport? = nil) {
        self.readyFrames = readyFrames
        self.completedCount = completedCount
        self.newlyLateGap = newlyLateGap
    }
}

/// Pure frame reassembly store implementing contract Rules 1 through 5.
public struct FrameStore: Sendable {
    private static let maxBufferedFrames = 64
    private static let maxPooledPartials = 4
    private static let submittedRetentionWindow: UInt32 = 256

    private let maxFrameBytes: Int
    var frames: [UInt32: PartialVideoFrame] = [:]
    private var partialPool: [PartialVideoFrame] = []
    var submittedFrames: Set<UInt32> = []
    var unseenOverdueSinceUs: [UInt32: UInt64] = [:]
    var lastReportedGapFrame: UInt32?

    public internal(set) var highestFrame: UInt32 = 0
    public internal(set) var nextExpectedFrame: UInt32 = 1
    public internal(set) var ackFrame: UInt32 = 0
    public internal(set) var ackMask: UInt32 = 0
    /// Rule 5: true at start and after any decoder reset until a keyframe enters the decoder.
    public internal(set) var needsKeyframe = true
    /// Newest-first timing entries for the last 4 completed frames.
    public internal(set) var recentTiming: [ScreenFrameTiming] = []

    public init(maxFrameBytes: Int = ScreenMediaConstants.maxFrameBytes) {
        self.maxFrameBytes = min(maxFrameBytes, ScreenMediaConstants.maxFrameBytes)
    }

    /// Feed one authenticated `VIDEO` packet at monotonic client stream time `arrivalUs`.
    public mutating func ingestVideo(_ packet: ScreenVideoPacket, arrivalUs: UInt64) -> FrameStoreStep {
        guard let plan = validatedPlan(for: packet) else {
            return FrameStoreStep()
        }
        if packet.frame > highestFrame {
            highestFrame = packet.frame
        }
        markOlderFramesOverdue(before: packet.frame, nowUs: arrivalUs)
        guard packet.frame >= nextExpectedFrame else {
            return FrameStoreStep(newlyLateGap: checkNewlyLateGap(nowUs: arrivalUs))
        }
        // Detach before mutating so refcount == 1 (zero CoW cloning on every shard).
        // Keep `removed` scoped strictly inside the `if` block so `-Onone` releases
        // it before `insertShard` mutates `slab`, `dataBits`, and `blockReceivedCounts`.
        let existed: Bool
        var partial: PartialVideoFrame
        if let removed = frames.removeValue(forKey: packet.frame) {
            existed = true
            partial = removed
        } else {
            existed = false
            partial = makePartial(packet: packet, plan: plan, arrivalUs: arrivalUs)
        }
        partial.mergeStageTimings(capture10us: packet.capture10us, encode10us: packet.encode10us)
        guard partial.insertShard(Int(packet.shard), payload: packet.payload) else {
            if existed {
                frames[packet.frame] = partial
            }
            return FrameStoreStep(newlyLateGap: checkNewlyLateGap(nowUs: arrivalUs))
        }
        var completedCount = 0
        if partial.tryAssemble(nowUs: arrivalUs) {
            completedCount = 1
            recordTiming(partial: partial, completeArrivalUs: arrivalUs)
        }
        if !existed, frames.count >= Self.maxBufferedFrames {
            evictOldestBufferedFrame()
        }
        frames[packet.frame] = partial
        let ready = completedCount > 0 ? drainDecodable() : []
        return FrameStoreStep(readyFrames: ready, completedCount: completedCount, newlyLateGap: checkNewlyLateGap(nowUs: arrivalUs))
    }

    private func validatedPlan(for packet: ScreenVideoPacket) -> ShardPlan? {
        guard packet.frame >= 1,
              Int(packet.frameBytes) >= 1,
              Int(packet.frameBytes) <= maxFrameBytes,
              let plan = ShardPlan(frameBytes: Int(packet.frameBytes), dataShards: Int(packet.dataShards)),
              plan.isValidShard(Int(packet.shard), payloadBytes: packet.payload.count) else
        {
            return nil
        }
        let isKeyframe = packet.flags.contains(.keyframe)
        let isHdr10 = packet.flags.contains(.hdr10)
        if let existing = frames[packet.frame] {
            guard existing.plan == plan,
                  existing.refFrame == packet.refFrame,
                  existing.isKeyframe == isKeyframe,
                  existing.isHdr10 == isHdr10 else
            {
                return nil
            }
        } else if packet.frame >= nextExpectedFrame,
                  !isKeyframe,
                  packet.frame >= nextExpectedFrame &+ UInt32(Self.maxBufferedFrames)
        {
            return nil
        }
        return plan
    }

    /// Feed an `IDLE` notice: marks any incomplete/unseen frames `<= newestFrame` overdue.
    public mutating func ingestIdle(_ packet: ScreenIdlePacket, arrivalUs: UInt64) -> FrameStoreStep {
        if packet.newestFrame > highestFrame {
            highestFrame = packet.newestFrame
        }
        if packet.newestFrame >= nextExpectedFrame {
            markFramesOverdueUpTo(packet.newestFrame, nowUs: arrivalUs)
        }
        return FrameStoreStep(newlyLateGap: checkNewlyLateGap(nowUs: arrivalUs))
    }

    /// True when an overdue incomplete or unseen frame has not yet been reported as a late gap.
    public var hasUnreportedOverdueFrame: Bool {
        guard highestFrame >= nextExpectedFrame else { return false }
        let limit = min(highestFrame, nextExpectedFrame &+ 64)
        var frame = nextExpectedFrame
        while frame <= limit {
            if let partial = frames[frame] {
                if !partial.isComplete, partial.overdueSinceUs != nil {
                    return lastReportedGapFrame != frame
                }
            } else if unseenOverdueSinceUs[frame] != nil {
                return lastReportedGapFrame != frame
            }
            if frame == UInt32.max {
                break
            }
            frame &+= 1
        }
        return false
    }

    /// Periodic poll at `nowUs` to detect when an overdue frame crosses the 1,000 µs late threshold.
    public mutating func pollLateGap(nowUs: UInt64) -> FrameGapReport? {
        checkNewlyLateGap(nowUs: nowUs)
    }

    /// Current late gap (if any) to include in any outgoing `REPORT`.
    public func currentLateGap(nowUs: UInt64) -> FrameGapReport? {
        guard highestFrame >= nextExpectedFrame else { return nil }
        let limit = min(highestFrame, nextExpectedFrame &+ 64)
        var frame = nextExpectedFrame
        while frame <= limit {
            if let partial = frames[frame] {
                if !partial.isComplete,
                   let overdue = partial.overdueSinceUs,
                   nowUs >= overdue,
                   (nowUs &- overdue) >= ScreenMediaConstants.lateFrameThresholdUs
                {
                    return FrameGapReport(gapFrame: frame, needed: partial.neededPerBlock())
                }
            } else if let overdue = unseenOverdueSinceUs[frame],
                      nowUs >= overdue,
                      (nowUs &- overdue) >= ScreenMediaConstants.lateFrameThresholdUs
            {
                return FrameGapReport(gapFrame: frame, needed: [])
            }
            if frame == UInt32.max {
                break
            }
            frame &+= 1
        }
        return nil
    }

    /// Record that a frame's decoded picture left the decoder (`ackFrame` / `ackMask`).
    public mutating func markDecoded(frame: UInt32) {
        guard frame >= 1 else { return }
        if ackFrame == 0 {
            ackFrame = frame
            ackMask = 0
            return
        }
        if frame > ackFrame {
            let shift = frame &- ackFrame
            if shift > 32 {
                ackMask = 0
            } else if shift == 32 {
                ackMask = 1 << 31
            } else {
                ackMask = (ackMask << shift) | (1 << (shift &- 1))
            }
            ackFrame = frame
        } else if frame < ackFrame {
            let diff = ackFrame &- frame
            if diff >= 1, diff <= 32 {
                ackMask |= (1 << (diff &- 1))
            }
        }
        pruneSubmittedFrames()
    }

    /// Decoder error or restart (Rule 5 & Rule 7): forget decoder reference state
    /// and request a keyframe until a fresh keyframe is decoded.
    public mutating func resetDecoderState() {
        submittedFrames.removeAll()
        needsKeyframe = true
        lastReportedGapFrame = nil
    }
}

private extension FrameStore {
    mutating func makePartial(packet: ScreenVideoPacket, plan: ShardPlan, arrivalUs: UInt64) -> PartialVideoFrame {
        var partial: PartialVideoFrame
        if var recycled = partialPool.popLast() {
            recycled.reset(packet: packet, plan: plan, arrivalUs: arrivalUs)
            partial = recycled
        } else {
            partial = PartialVideoFrame(packet: packet, plan: plan, arrivalUs: arrivalUs)
        }
        if let existingOverdue = unseenOverdueSinceUs[packet.frame] {
            partial.overdueSinceUs = existingOverdue
        }
        return partial
    }

    mutating func recycle(_ partial: PartialVideoFrame) {
        if partialPool.count < Self.maxPooledPartials {
            var cleaned = partial
            cleaned.assembledData = nil
            partialPool.append(cleaned)
        }
    }

    mutating func markOlderFramesOverdue(before newerFrame: UInt32, nowUs: UInt64) {
        guard newerFrame > nextExpectedFrame else { return }
        markFramesOverdueUpTo(newerFrame &- 1, nowUs: nowUs)
    }

    mutating func markFramesOverdueUpTo(_ maxFrame: UInt32, nowUs: UInt64) {
        let clampedMax = min(maxFrame, nextExpectedFrame &+ 64)
        var frame = nextExpectedFrame
        while frame <= clampedMax {
            if var partial = frames.removeValue(forKey: frame) {
                if !partial.isComplete, partial.overdueSinceUs == nil {
                    partial.overdueSinceUs = nowUs
                }
                frames[frame] = partial
            } else if unseenOverdueSinceUs[frame] == nil {
                unseenOverdueSinceUs[frame] = nowUs
            }
            if frame == UInt32.max {
                break
            }
            frame &+= 1
        }
    }

    /// Drains ready frames in ascending frame order without allocating a sorted keys array.
    mutating func drainDecodable() -> [ReadyVideoFrame] {
        var ready: [ReadyVideoFrame] = []
        while let nextKey = lowestDecodableFrameKey(),
              let partial = frames[nextKey],
              let data = partial.assembledData,
              let completeUs = partial.completeArrivalUs
        {
            dropOlderFrames(upToAndIncluding: nextKey)
            submittedFrames.insert(nextKey)
            if partial.isKeyframe {
                needsKeyframe = false
            }
            nextExpectedFrame = nextKey &+ 1
            if let reported = lastReportedGapFrame, reported <= nextKey {
                lastReportedGapFrame = nil
            }
            ready.append(ReadyVideoFrame(
                frame: partial.frame,
                refFrame: partial.refFrame,
                isKeyframe: partial.isKeyframe,
                isHdr10: partial.isHdr10,
                data: data,
                firstArrivalUs: partial.firstArrivalUs,
                completeArrivalUs: completeUs,
                sendTimeUs: partial.sendTimeUs,
                captureAgeUs: partial.captureAgeUs,
                capture10us: partial.capture10us,
                encode10us: partial.encode10us
            ))
        }
        return ready
    }

    func lowestDecodableFrameKey() -> UInt32? {
        var best: UInt32?
        for (key, partial) in frames where partial.isComplete && isDecodable(partial) {
            if best == nil || key < (best ?? UInt32.max) {
                best = key
            }
        }
        return best
    }

    func isDecodable(_ partial: PartialVideoFrame) -> Bool {
        if partial.isKeyframe {
            return true
        }
        return !needsKeyframe && submittedFrames.contains(partial.refFrame)
    }

    mutating func dropOlderFrames(upToAndIncluding frame: UInt32) {
        for key in frames.keys where key <= frame {
            if let removed = frames.removeValue(forKey: key) {
                recycle(removed)
            }
        }
        for key in unseenOverdueSinceUs.keys where key <= frame {
            unseenOverdueSinceUs.removeValue(forKey: key)
        }
    }

    mutating func evictOldestBufferedFrame() {
        if let oldest = frames.keys.min(), let removed = frames.removeValue(forKey: oldest) {
            recycle(removed)
        }
    }

    mutating func pruneSubmittedFrames() {
        guard ackFrame > Self.submittedRetentionWindow,
              submittedFrames.count > Int(Self.submittedRetentionWindow) else
        {
            return
        }
        let floor = ackFrame &- Self.submittedRetentionWindow
        submittedFrames = submittedFrames.filter { $0 >= floor }
    }

    mutating func recordTiming(partial: PartialVideoFrame, completeArrivalUs: UInt64) {
        let span = completeArrivalUs >= partial.firstArrivalUs ? (completeArrivalUs &- partial.firstArrivalUs) : 0
        let entry = ScreenFrameTiming(
            frame: partial.frame,
            firstArrivalUs: UInt32(truncatingIfNeeded: partial.firstArrivalUs),
            spanUs: UInt16(min(span, UInt64(UInt16.max))),
            packets: UInt16(min(partial.packetsAccepted, Int(UInt16.max)))
        )
        recentTiming.insert(entry, at: 0)
        if recentTiming.count > ScreenMediaConstants.maxTimingEntries {
            recentTiming.removeLast(recentTiming.count - ScreenMediaConstants.maxTimingEntries)
        }
    }

    mutating func checkNewlyLateGap(nowUs: UInt64) -> FrameGapReport? {
        guard let gap = currentLateGap(nowUs: nowUs) else {
            lastReportedGapFrame = nil
            return nil
        }
        if lastReportedGapFrame != gap.gapFrame {
            lastReportedGapFrame = gap.gapFrame
            return gap
        }
        return nil
    }
}
