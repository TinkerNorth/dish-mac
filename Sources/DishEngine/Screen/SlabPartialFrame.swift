// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import Foundation

/// Per-frame mutable reassembly slot reusing preallocated slab & parity storage.
final class SlabPartialFrame {
    var frame: UInt32 = 0
    var refFrame: UInt32 = 0
    var isKeyframe = false
    var isHdr10 = false
    var isChroma444 = false
    var plan: ShardPlan?
    var firstArrivalUs: UInt64 = 0
    var sendTimeUs: UInt32 = 0
    var captureAgeUs: UInt32 = 0
    var capture10us: UInt16 = 0
    var encode10us: UInt16 = 0

    var slab: FrameSlab?
    var dataBits: [UInt64] = []
    var blockReceivedCounts: [Int] = []
    var parityRowsByBlock: [[UInt32]] = []
    var parityOffsetsByBlock: [[Int]] = []
    var parityBuffer = FrameSlab(initialCapacity: 64 * 1024)
    var parityUsedBytes = 0
    var dataReceivedCount = 0
    var completedBlocks = 0
    var packetsAccepted = 0
    var completeArrivalUs: UInt64?
    var overdueSinceUs: UInt64?

    var isComplete: Bool {
        completeArrivalUs != nil
    }

    func reset(packet: ScreenVideoPacket, plan: ShardPlan, slab: FrameSlab, arrivalUs: UInt64) {
        frame = packet.frame
        refFrame = packet.refFrame
        isKeyframe = packet.flags.contains(.keyframe)
        isHdr10 = packet.flags.contains(.hdr10)
        isChroma444 = packet.flags.contains(.chroma444)
        self.plan = plan
        self.slab = slab
        firstArrivalUs = arrivalUs
        sendTimeUs = packet.sendTimeUs
        captureAgeUs = packet.captureAgeUs
        capture10us = packet.capture10us
        encode10us = packet.encode10us

        let bitWords = (plan.dataShards + 63) / 64
        dataBits.removeAll(keepingCapacity: true)
        for _ in 0 ..< bitWords {
            dataBits.append(0)
        }
        blockReceivedCounts.removeAll(keepingCapacity: true)
        for _ in 0 ..< plan.blocks {
            blockReceivedCounts.append(0)
        }
        parityRowsByBlock.removeAll(keepingCapacity: true)
        parityOffsetsByBlock.removeAll(keepingCapacity: true)
        parityUsedBytes = 0
        dataReceivedCount = 0
        completedBlocks = 0
        packetsAccepted = 0
        completeArrivalUs = nil
        overdueSinceUs = nil
    }

    func mergeStageTimings(capture10us: UInt16, encode10us: UInt16) {
        if self.capture10us == 0, capture10us > 0 {
            self.capture10us = capture10us
        }
        if self.encode10us == 0, encode10us > 0 {
            self.encode10us = encode10us
        }
    }

    func insertShard(_ shard: Int, payload: Data) -> Bool {
        guard !isComplete, let plan else { return false }
        return shard < plan.dataShards
            ? insertDataShard(shard, plan: plan, payload: payload)
            : insertParityShard(shard, plan: plan, payload: payload)
    }

    private func insertDataShard(_ shard: Int, plan: ShardPlan, payload: Data) -> Bool {
        guard let slab,
              let expected = plan.expectedDataShardLength(index: shard),
              payload.count == expected,
              !hasDataShard(shard) else { return false }
        let offset = shard * plan.shardSize
        payload.withUnsafeBytes { src in
            guard let srcBase = src.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return }
            slab.pointer.advanced(by: offset).update(from: srcBase, count: expected)
        }
        dataBits[shard >> 6] |= 1 << (shard & 63)
        dataReceivedCount += 1
        incrementBlockReceived(shard % plan.blocks, plan: plan)
        packetsAccepted += 1
        return true
    }

    private func insertParityShard(_ shard: Int, plan: ShardPlan, payload: Data) -> Bool {
        guard payload.count == plan.shardSize,
              let mapped = plan.blockAndRow(forParityShard: shard) else { return false }
        if parityRowsByBlock.isEmpty {
            parityRowsByBlock = [[UInt32]](repeating: [], count: plan.blocks)
            parityOffsetsByBlock = [[Int]](repeating: [], count: plan.blocks)
        }
        let rowU32 = UInt32(mapped.row)
        guard !parityRowsByBlock[mapped.block].contains(rowU32) else { return false }
        let offset = parityUsedBytes
        let nextUsed = offset + payload.count
        parityBuffer.reserve(nextUsed)
        payload.withUnsafeBytes { src in
            guard let srcBase = src.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return }
            parityBuffer.pointer.advanced(by: offset).update(from: srcBase, count: payload.count)
        }
        parityUsedBytes = nextUsed
        parityRowsByBlock[mapped.block].append(rowU32)
        parityOffsetsByBlock[mapped.block].append(offset)
        incrementBlockReceived(mapped.block, plan: plan)
        packetsAccepted += 1
        return true
    }

    private func incrementBlockReceived(_ block: Int, plan: ShardPlan) {
        let needed = plan.blockDataCount(for: block)
        let before = blockReceivedCounts[block]
        blockReceivedCounts[block] = before + 1
        if before < needed, before + 1 >= needed {
            completedBlocks += 1
        }
    }

    func tryAssemble(nowUs: UInt64) -> Bool {
        guard !isComplete, let plan, completedBlocks == plan.blocks, let slab else { return false }
        if dataReceivedCount == plan.dataShards {
            completeArrivalUs = nowUs
            return true
        }
        for block in 0 ..< plan.blocks {
            let blockSize = plan.blockDataCount(for: block)
            guard !isBlockAllDataPresent(block: block, blockSize: blockSize, plan: plan) else { continue }
            guard block < parityRowsByBlock.count else { return false }
            let rows = parityRowsByBlock[block]
            let offsets = parityOffsetsByBlock[block]
            let parityPtrs = offsets.map { UnsafePointer<UInt8>(parityBuffer.pointer.advanced(by: $0)) }
            let ok = SimdBlockRebuilder.rebuildBlockInPlace(
                slab: slab.pointer,
                plan: plan,
                block: block,
                dataBits: dataBits,
                parityRows: rows,
                paritySlabs: parityPtrs
            )
            guard ok else { return false }
        }
        completeArrivalUs = nowUs
        return true
    }

    private func isBlockAllDataPresent(block: Int, blockSize: Int, plan: ShardPlan) -> Bool {
        for pos in 0 ..< blockSize where !hasDataShard(pos * plan.blocks + block) {
            return false
        }
        return true
    }

    func neededPerBlock() -> [UInt8] {
        guard let plan else { return [] }
        return (0 ..< plan.blocks).map { block in
            UInt8(clamping: max(0, plan.blockDataCount(for: block) - blockReceivedCounts[block]))
        }
    }

    private func hasDataShard(_ shard: Int) -> Bool {
        (dataBits[shard >> 6] & (1 << (shard & 63))) != 0
    }
}
