// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.
//
// Protocol-6 video frame reassembly, RS block recovery, decode-order emission,
// late-frame gap detection, timing ring, and ackFrame/ackMask tracking
// (satellite/docs/contract.md §What a viewer does with frames).

import Foundation

/// A complete, decodable video frame ready to hand straight to the decoder.
public struct ReadyVideoFrame: Equatable, Sendable {
    public let frame: UInt32
    public let refFrame: UInt32
    public let isKeyframe: Bool
    public let data: Data
    public let firstArrivalUs: UInt64
    public let completeArrivalUs: UInt64
    public let sendTimeUs: UInt32
    public let captureAgeUs: UInt32

    public init(
        frame: UInt32,
        refFrame: UInt32,
        isKeyframe: Bool,
        data: Data,
        firstArrivalUs: UInt64,
        completeArrivalUs: UInt64,
        sendTimeUs: UInt32,
        captureAgeUs: UInt32
    ) {
        self.frame = frame
        self.refFrame = refFrame
        self.isKeyframe = isKeyframe
        self.data = data
        self.firstArrivalUs = firstArrivalUs
        self.completeArrivalUs = completeArrivalUs
        self.sendTimeUs = sendTimeUs
        self.captureAgeUs = captureAgeUs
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
    private static let submittedRetentionWindow: UInt32 = 256

    private let maxFrameBytes: Int
    var frames: [UInt32: PartialVideoFrame] = [:]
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
        let existed = frames[packet.frame] != nil
        var partial = frames[packet.frame] ?? makePartial(packet: packet, plan: plan, arrivalUs: arrivalUs)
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
        let ready = drainDecodable()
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
        if let existing = frames[packet.frame] {
            guard existing.plan == plan,
                  existing.refFrame == packet.refFrame,
                  existing.isKeyframe == isKeyframe else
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

struct PartialVideoFrame: Sendable {
    struct BlockState: Sendable {
        let dataCount: Int
        var dataHave: [Int: [UInt8]] = [:]
        var parityHave: [Int: [UInt8]] = [:]

        var isComplete: Bool {
            dataHave.count + parityHave.count >= dataCount
        }

        var missingCount: Int {
            max(0, dataCount - (dataHave.count + parityHave.count))
        }
    }

    let frame: UInt32
    let refFrame: UInt32
    let isKeyframe: Bool
    let plan: ShardPlan
    let firstArrivalUs: UInt64
    let sendTimeUs: UInt32
    let captureAgeUs: UInt32
    var blocks: [BlockState]
    var packetsAccepted = 0
    var completeArrivalUs: UInt64?
    var assembledData: Data?
    var overdueSinceUs: UInt64?

    var isComplete: Bool {
        assembledData != nil
    }

    mutating func insertShard(_ shard: Int, payload: Data) -> Bool {
        guard !isComplete else { return false }
        if shard < plan.dataShards {
            guard let expected = plan.expectedDataShardLength(index: shard),
                  payload.count == expected,
                  let mapped = plan.blockAndPosition(forDataShard: shard),
                  blocks[mapped.block].dataHave[mapped.position] == nil else
            {
                return false
            }
            blocks[mapped.block].dataHave[mapped.position] = [UInt8](payload)
            packetsAccepted += 1
            return true
        }
        guard payload.count == plan.shardSize,
              let mapped = plan.blockAndRow(forParityShard: shard),
              blocks[mapped.block].parityHave[mapped.row] == nil else
        {
            return false
        }
        blocks[mapped.block].parityHave[mapped.row] = [UInt8](payload)
        packetsAccepted += 1
        return true
    }

    mutating func tryAssemble(nowUs: UInt64) -> Bool {
        guard !isComplete, blocks.allSatisfy(\.isComplete) else { return false }
        var rebuiltBlocks: [[[UInt8]]] = []
        rebuiltBlocks.reserveCapacity(plan.blocks)
        for block in blocks {
            guard let recovered = ShardRebuild.rebuildBlock(
                blockSize: block.dataCount,
                shardSize: plan.shardSize,
                dataHave: block.dataHave,
                parityHave: block.parityHave
            ) else {
                return false
            }
            rebuiltBlocks.append(recovered)
        }
        var raw = Data(capacity: plan.frameBytes)
        for shardIndex in 0 ..< plan.dataShards {
            let shardBytes = rebuiltBlocks[shardIndex % plan.blocks][shardIndex / plan.blocks]
            let take = min(shardBytes.count, plan.frameBytes - raw.count)
            if take > 0 {
                raw.append(contentsOf: shardBytes.prefix(take))
            }
        }
        guard raw.count == plan.frameBytes else { return false }
        assembledData = raw
        completeArrivalUs = nowUs
        return true
    }

    func neededPerBlock() -> [UInt8] {
        blocks.map { UInt8(clamping: $0.missingCount) }
    }
}

private extension FrameStore {
    func makePartial(packet: ScreenVideoPacket, plan: ShardPlan, arrivalUs: UInt64) -> PartialVideoFrame {
        let blocks = plan.blockData.map { PartialVideoFrame.BlockState(dataCount: $0) }
        var partial = PartialVideoFrame(
            frame: packet.frame,
            refFrame: packet.refFrame,
            isKeyframe: packet.flags.contains(.keyframe),
            plan: plan,
            firstArrivalUs: arrivalUs,
            sendTimeUs: packet.sendTimeUs,
            captureAgeUs: packet.captureAgeUs,
            blocks: blocks
        )
        if let existingOverdue = unseenOverdueSinceUs[packet.frame] {
            partial.overdueSinceUs = existingOverdue
        }
        return partial
    }

    mutating func markOlderFramesOverdue(before newerFrame: UInt32, nowUs: UInt64) {
        guard newerFrame > nextExpectedFrame else { return }
        markFramesOverdueUpTo(newerFrame &- 1, nowUs: nowUs)
    }

    mutating func markFramesOverdueUpTo(_ maxFrame: UInt32, nowUs: UInt64) {
        let clampedMax = min(maxFrame, nextExpectedFrame &+ 64)
        var frame = nextExpectedFrame
        while frame <= clampedMax {
            if var partial = frames[frame] {
                if !partial.isComplete, partial.overdueSinceUs == nil {
                    partial.overdueSinceUs = nowUs
                    frames[frame] = partial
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

    mutating func drainDecodable() -> [ReadyVideoFrame] {
        var ready: [ReadyVideoFrame] = []
        while true {
            let sorted = frames.keys.sorted()
            guard let nextKey = sorted.first(where: { isDecodable($0) }),
                  let partial = frames[nextKey],
                  let data = partial.assembledData,
                  let completeUs = partial.completeArrivalUs else
            {
                break
            }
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
                data: data,
                firstArrivalUs: partial.firstArrivalUs,
                completeArrivalUs: completeUs,
                sendTimeUs: partial.sendTimeUs,
                captureAgeUs: partial.captureAgeUs
            ))
        }
        return ready
    }

    func isDecodable(_ frame: UInt32) -> Bool {
        guard let partial = frames[frame], partial.isComplete else { return false }
        if partial.isKeyframe {
            return true
        }
        return !needsKeyframe && submittedFrames.contains(partial.refFrame)
    }

    mutating func dropOlderFrames(upToAndIncluding frame: UInt32) {
        for key in frames.keys where key <= frame {
            frames.removeValue(forKey: key)
        }
        for key in unseenOverdueSinceUs.keys where key <= frame {
            unseenOverdueSinceUs.removeValue(forKey: key)
        }
    }

    mutating func evictOldestBufferedFrame() {
        if let oldest = frames.keys.min() {
            frames.removeValue(forKey: oldest)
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
