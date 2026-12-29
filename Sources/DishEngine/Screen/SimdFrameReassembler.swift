// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.
//
// Zero-alloc, SIMD-accelerated Protocol 6/7 video frame reassembler running on
// `ThreadRole.mediaReceive`: writes data shards directly into pre-allocated
// `FrameSlab`s (zero per-frame `Data(count:)` calloc), recovers lost shards
// via NEON/SSSE3/AVX2 `dish_rs_rebuild_block`, and implements contract Rules 1-5.

import DishCore
import Foundation

/// A complete frame backed by a leased `FrameSlab` (recycled immediately after
/// VideoToolbox copies/packs the frame into a `CMSampleBuffer`).
struct SlabReadyVideoFrame {
    let frame: UInt32
    let refFrame: UInt32
    let isKeyframe: Bool
    let isHdr10: Bool
    let isChroma444: Bool
    let slab: FrameSlab
    let byteCount: Int
    let firstArrivalUs: UInt64
    let completeArrivalUs: UInt64
    let sendTimeUs: UInt32
    let captureAgeUs: UInt32
    let capture10us: UInt16
    let encode10us: UInt16
}

struct SimdFrameStep {
    var completedCount = 0
    var newlyLateGap: FrameGapReport?
}

/// Zero-alloc SIMD frame store owned exclusively by `ScreenMediaSession`'s `mediaReceive` loop.
final class SimdFrameReassembler {
    private static let maxBufferedFrames = 64
    private static let maxPooledPartials = 8
    private static let submittedRetentionWindow: UInt32 = 256

    private let maxFrameBytes: Int
    private let slabPool = FrameSlabPool()
    private var frames: [UInt32: SlabPartialFrame] = [:]
    private var partialPool: [SlabPartialFrame] = []
    private var submittedFrames: Set<UInt32> = []
    private var unseenOverdueSinceUs: [UInt32: UInt64] = [:]
    private var lastReportedGapFrame: UInt32?
    private var keysToDrop: [UInt32] = []
    private(set) var readyFrames: [SlabReadyVideoFrame] = []

    private(set) var highestFrame: UInt32 = 0
    private(set) var nextExpectedFrame: UInt32 = 1
    private(set) var ackFrame: UInt32 = 0
    private(set) var ackMask: UInt32 = 0
    private(set) var needsKeyframe = true
    private(set) var recentTiming: [ScreenFrameTiming] = []

    init(maxFrameBytes: Int = ScreenMediaConstants.maxFrameBytes) {
        self.maxFrameBytes = min(maxFrameBytes, ScreenMediaConstants.maxFrameBytes)
        frames.reserveCapacity(16)
        unseenOverdueSinceUs.reserveCapacity(16)
        submittedFrames.reserveCapacity(Int(Self.submittedRetentionWindow) + 64)
        keysToDrop.reserveCapacity(32)
        readyFrames.reserveCapacity(4)
        recentTiming.reserveCapacity(ScreenMediaConstants.maxTimingEntries + 1)
    }

    func clearReadyFrames() {
        readyFrames.removeAll(keepingCapacity: true)
    }

    func recycleSlab(_ slab: FrameSlab) {
        slabPool.recycle(slab)
    }

    func ingestVideo(_ packet: ScreenVideoPacket, arrivalUs: UInt64) -> SimdFrameStep {
        readyFrames.removeAll(keepingCapacity: true)
        guard let plan = validatedPlan(for: packet) else { return SimdFrameStep() }
        if packet.frame > highestFrame {
            highestFrame = packet.frame
        }
        markOlderFramesOverdue(before: packet.frame, nowUs: arrivalUs)
        guard packet.frame >= nextExpectedFrame else {
            return SimdFrameStep(newlyLateGap: checkNewlyLateGap(nowUs: arrivalUs))
        }
        let partial: SlabPartialFrame
        let existed: Bool
        if let existing = frames[packet.frame] {
            existed = true
            partial = existing
        } else {
            existed = false
            partial = makePartial(packet: packet, plan: plan, arrivalUs: arrivalUs)
            if frames.count >= Self.maxBufferedFrames {
                evictOldestBufferedFrame()
            }
            frames[packet.frame] = partial
        }
        partial.mergeStageTimings(capture10us: packet.capture10us, encode10us: packet.encode10us)
        guard partial.insertShard(Int(packet.shard), payload: packet.payload) else {
            if !existed {
                if let removed = frames.removeValue(forKey: packet.frame) {
                    recyclePartial(removed)
                }
            }
            return SimdFrameStep(newlyLateGap: checkNewlyLateGap(nowUs: arrivalUs))
        }
        var completedCount = 0
        if partial.tryAssemble(nowUs: arrivalUs) {
            completedCount = 1
            recordTiming(partial: partial, completeArrivalUs: arrivalUs)
        }
        if completedCount > 0 {
            drainDecodableIntoReady()
        }
        return SimdFrameStep(
            completedCount: completedCount,
            newlyLateGap: checkNewlyLateGap(nowUs: arrivalUs)
        )
    }

    func ingestIdle(_ packet: ScreenIdlePacket, arrivalUs: UInt64) -> SimdFrameStep {
        if packet.newestFrame > highestFrame {
            highestFrame = packet.newestFrame
        }
        if packet.newestFrame >= nextExpectedFrame {
            markFramesOverdueUpTo(packet.newestFrame, nowUs: arrivalUs)
        }
        return SimdFrameStep(newlyLateGap: checkNewlyLateGap(nowUs: arrivalUs))
    }

    var hasUnreportedOverdueFrame: Bool {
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

    func pollLateGap(nowUs: UInt64) -> FrameGapReport? {
        checkNewlyLateGap(nowUs: nowUs)
    }

    func currentLateGap(nowUs: UInt64) -> FrameGapReport? {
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

    func markDecoded(frame: UInt32) {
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

    func resetDecoderState() {
        submittedFrames.removeAll()
        needsKeyframe = true
        lastReportedGapFrame = nil
    }

    /// Cold-reset-only cleanup (`ERR-WIRE-16`): recycles all partials and trims oversized slabs.
    func resetForColdTeardown() {
        for partial in frames.values {
            recyclePartial(partial)
        }
        frames.removeAll(keepingCapacity: false)
        unseenOverdueSinceUs.removeAll(keepingCapacity: false)
        submittedFrames.removeAll(keepingCapacity: false)
        readyFrames.removeAll(keepingCapacity: false)
        recentTiming.removeAll(keepingCapacity: false)
        slabPool.trimOversized()
        needsKeyframe = true
        lastReportedGapFrame = nil
    }

    // MARK: - Helpers

    private func validatedPlan(for packet: ScreenVideoPacket) -> ShardPlan? {
        guard packet.frame >= 1,
              Int(packet.frameBytes) >= 1,
              Int(packet.frameBytes) <= maxFrameBytes,
              let plan = ShardPlan(frameBytes: Int(packet.frameBytes), dataShards: Int(packet.dataShards)),
              plan.isValidShard(Int(packet.shard), payloadBytes: packet.payload.count) else { return nil }
        let isKeyframe = packet.flags.contains(.keyframe)
        let isHdr10 = packet.flags.contains(.hdr10)
        if let existing = frames[packet.frame] {
            guard existing.plan == plan,
                  existing.refFrame == packet.refFrame,
                  existing.isKeyframe == isKeyframe,
                  existing.isHdr10 == isHdr10 else { return nil }
        } else if packet.frame >= nextExpectedFrame,
                  !isKeyframe,
                  packet.frame >= nextExpectedFrame &+ UInt32(Self.maxBufferedFrames)
        {
            return nil
        }
        return plan
    }

    private func makePartial(packet: ScreenVideoPacket, plan: ShardPlan, arrivalUs: UInt64) -> SlabPartialFrame {
        // Reserve full `dataShards * shardSize` so RS recovery can pad the last shard safely in place.
        let slab = slabPool.checkout(minBytes: max(plan.frameBytes, plan.dataShards * plan.shardSize))
        let partial = partialPool.popLast() ?? SlabPartialFrame()
        partial.reset(packet: packet, plan: plan, slab: slab, arrivalUs: arrivalUs)
        if let existingOverdue = unseenOverdueSinceUs[packet.frame] {
            partial.overdueSinceUs = existingOverdue
        }
        return partial
    }

    private func recyclePartial(_ partial: SlabPartialFrame) {
        if let slab = partial.slab {
            slabPool.recycle(slab)
            partial.slab = nil
        }
        if partialPool.count < Self.maxPooledPartials {
            partialPool.append(partial)
        }
    }

    private func markOlderFramesOverdue(before newerFrame: UInt32, nowUs: UInt64) {
        guard newerFrame > nextExpectedFrame else { return }
        markFramesOverdueUpTo(newerFrame &- 1, nowUs: arrivalUsOrZero(nowUs))
    }

    private func arrivalUsOrZero(_ nowUs: UInt64) -> UInt64 {
        nowUs
    }

    private func markFramesOverdueUpTo(_ maxFrame: UInt32, nowUs: UInt64) {
        let clampedMax = min(maxFrame, nextExpectedFrame &+ 64)
        var frame = nextExpectedFrame
        while frame <= clampedMax {
            if let partial = frames[frame] {
                if !partial.isComplete, partial.overdueSinceUs == nil {
                    partial.overdueSinceUs = nowUs
                }
            } else if unseenOverdueSinceUs[frame] == nil {
                unseenOverdueSinceUs[frame] = nowUs
            }
            if frame == UInt32.max {
                break
            }
            frame &+= 1
        }
    }

    private func drainDecodableIntoReady() {
        while let nextKey = lowestDecodableFrameKey(),
              let partial = frames[nextKey],
              let plan = partial.plan,
              let slab = partial.slab,
              let completeUs = partial.completeArrivalUs
        {
            partial.slab = nil // Detach ownership to caller (`ScreenMediaSession` recycles after decode submit).
            let byteCount = plan.frameBytes
            let item = SlabReadyVideoFrame(
                frame: partial.frame,
                refFrame: partial.refFrame,
                isKeyframe: partial.isKeyframe,
                isHdr10: partial.isHdr10,
                isChroma444: partial.isChroma444,
                slab: slab,
                byteCount: byteCount,
                firstArrivalUs: partial.firstArrivalUs,
                completeArrivalUs: completeUs,
                sendTimeUs: partial.sendTimeUs,
                captureAgeUs: partial.captureAgeUs,
                capture10us: partial.capture10us,
                encode10us: partial.encode10us
            )
            dropOlderFrames(upToAndIncluding: nextKey)
            submittedFrames.insert(nextKey)
            if item.isKeyframe {
                needsKeyframe = false
            }
            nextExpectedFrame = nextKey &+ 1
            if let reported = lastReportedGapFrame, reported <= nextKey {
                lastReportedGapFrame = nil
            }
            readyFrames.append(item)
        }
    }

    private func lowestDecodableFrameKey() -> UInt32? {
        var best: UInt32?
        for (key, partial) in frames where partial.isComplete && isDecodable(partial) {
            if best == nil || key < (best ?? UInt32.max) {
                best = key
            }
        }
        return best
    }

    private func isDecodable(_ partial: SlabPartialFrame) -> Bool {
        partial.isKeyframe || (!needsKeyframe && submittedFrames.contains(partial.refFrame))
    }
}

private extension SimdFrameReassembler {
    func dropOlderFrames(upToAndIncluding frame: UInt32) {
        keysToDrop.removeAll(keepingCapacity: true)
        for key in frames.keys where key <= frame {
            keysToDrop.append(key)
        }
        for key in keysToDrop {
            if let removed = frames.removeValue(forKey: key) {
                recyclePartial(removed)
            }
        }
        keysToDrop.removeAll(keepingCapacity: true)
        for key in unseenOverdueSinceUs.keys where key <= frame {
            keysToDrop.append(key)
        }
        for key in keysToDrop {
            unseenOverdueSinceUs.removeValue(forKey: key)
        }
    }

    func evictOldestBufferedFrame() {
        if let oldest = frames.keys.min(), let removed = frames.removeValue(forKey: oldest) {
            recyclePartial(removed)
        }
    }

    func pruneSubmittedFrames() {
        guard ackFrame > Self.submittedRetentionWindow,
              submittedFrames.count > Int(Self.submittedRetentionWindow) else { return }
        let floor = ackFrame &- Self.submittedRetentionWindow
        keysToDrop.removeAll(keepingCapacity: true)
        for frame in submittedFrames where frame < floor {
            keysToDrop.append(frame)
        }
        for frame in keysToDrop {
            submittedFrames.remove(frame)
        }
    }

    func recordTiming(partial: SlabPartialFrame, completeArrivalUs: UInt64) {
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

    func checkNewlyLateGap(nowUs: UInt64) -> FrameGapReport? {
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
