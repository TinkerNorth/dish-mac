// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Foundation

/// Flat-slab partial frame buffer: data shards write directly into `slab` at
/// `shard * plan.shardSize`, skipping RS rebuild completely at 0% loss.
struct PartialVideoFrame: Sendable {
    var frame: UInt32
    var refFrame: UInt32
    var isKeyframe: Bool
    var plan: ShardPlan
    var firstArrivalUs: UInt64
    var sendTimeUs: UInt32
    var captureAgeUs: UInt32

    private var slab: Data
    private var dataBits: [UInt64]
    private var blockReceivedCounts: [Int]
    private var parityByBlock: [[Int: [UInt8]]]
    private var dataReceivedCount = 0
    private var completedBlocks = 0

    var packetsAccepted = 0
    var completeArrivalUs: UInt64?
    var assembledData: Data?
    var overdueSinceUs: UInt64?

    init(
        frame: UInt32,
        refFrame: UInt32,
        isKeyframe: Bool,
        plan: ShardPlan,
        firstArrivalUs: UInt64,
        sendTimeUs: UInt32,
        captureAgeUs: UInt32
    ) {
        self.frame = frame
        self.refFrame = refFrame
        self.isKeyframe = isKeyframe
        self.plan = plan
        self.firstArrivalUs = firstArrivalUs
        self.sendTimeUs = sendTimeUs
        self.captureAgeUs = captureAgeUs
        slab = Data(count: plan.frameBytes)
        let bitWords = (plan.dataShards + 63) / 64
        dataBits = [UInt64](repeating: 0, count: bitWords)
        blockReceivedCounts = [Int](repeating: 0, count: plan.blocks)
        parityByBlock = []
    }

    /// Reuses existing metadata arrays (and any unconsumed slab storage) across
    /// frames in `FrameStore`'s pool to avoid per-frame metadata heap allocations.
    mutating func reset(
        frame: UInt32,
        refFrame: UInt32,
        isKeyframe: Bool,
        plan: ShardPlan,
        firstArrivalUs: UInt64,
        sendTimeUs: UInt32,
        captureAgeUs: UInt32
    ) {
        self.frame = frame
        self.refFrame = refFrame
        self.isKeyframe = isKeyframe
        self.plan = plan
        self.firstArrivalUs = firstArrivalUs
        self.sendTimeUs = sendTimeUs
        self.captureAgeUs = captureAgeUs
        slab = Data(count: plan.frameBytes)
        let bitWords = (plan.dataShards + 63) / 64
        dataBits.removeAll(keepingCapacity: true)
        var wordIdx = 0
        while wordIdx < bitWords {
            dataBits.append(0)
            wordIdx += 1
        }
        blockReceivedCounts.removeAll(keepingCapacity: true)
        var blockIdx = 0
        while blockIdx < plan.blocks {
            blockReceivedCounts.append(0)
            blockIdx += 1
        }
        parityByBlock.removeAll(keepingCapacity: true)
        dataReceivedCount = 0
        completedBlocks = 0
        packetsAccepted = 0
        completeArrivalUs = nil
        assembledData = nil
        overdueSinceUs = nil
    }

    var isComplete: Bool {
        assembledData != nil
    }

    mutating func insertShard(_ shard: Int, payload: Data) -> Bool {
        guard !isComplete else { return false }
        if shard < plan.dataShards {
            return insertDataShard(shard, payload: payload)
        }
        return insertParityShard(shard, payload: payload)
    }

    private mutating func insertDataShard(_ shard: Int, payload: Data) -> Bool {
        guard let expected = plan.expectedDataShardLength(index: shard),
              payload.count == expected,
              !hasDataShard(shard) else
        {
            return false
        }
        let offset = shard * plan.shardSize
        slab.withUnsafeMutableBytes { dst in
            payload.withUnsafeBytes { src in
                guard let dstBase = dst.baseAddress, let srcBase = src.baseAddress else { return }
                dstBase.advanced(by: offset).copyMemory(from: srcBase, byteCount: expected)
            }
        }
        markDataShard(shard)
        dataReceivedCount += 1
        let block = shard % plan.blocks
        incrementBlockReceived(block)
        packetsAccepted += 1
        return true
    }

    private mutating func insertParityShard(_ shard: Int, payload: Data) -> Bool {
        guard payload.count == plan.shardSize,
              let mapped = plan.blockAndRow(forParityShard: shard) else
        {
            return false
        }
        if parityByBlock.isEmpty {
            parityByBlock = [[Int: [UInt8]]](repeating: [:], count: plan.blocks)
        }
        guard parityByBlock[mapped.block][mapped.row] == nil else {
            return false
        }
        parityByBlock[mapped.block][mapped.row] = [UInt8](payload)
        incrementBlockReceived(mapped.block)
        packetsAccepted += 1
        return true
    }

    private mutating func incrementBlockReceived(_ block: Int) {
        let needed = plan.blockDataCount(for: block)
        let before = blockReceivedCounts[block]
        blockReceivedCounts[block] = before + 1
        if before < needed, before + 1 >= needed {
            completedBlocks += 1
        }
    }

    mutating func tryAssemble(nowUs: UInt64) -> Bool {
        guard !isComplete, completedBlocks == plan.blocks else { return false }
        // Fast path (0% loss): every data shard is already in place inside `slab`.
        if dataReceivedCount == plan.dataShards {
            assembledData = slab
            slab = Data()
            completeArrivalUs = nowUs
            return true
        }
        // Recovery path: invoke Cauchy RS only for blocks missing data shards.
        for block in 0 ..< plan.blocks {
            let blockSize = plan.blockDataCount(for: block)
            guard !isBlockAllDataPresent(block: block, blockSize: blockSize) else { continue }
            guard recoverMissingBlock(block: block, blockSize: blockSize) else { return false }
        }
        assembledData = slab
        slab = Data()
        completeArrivalUs = nowUs
        return true
    }

    private func isBlockAllDataPresent(block: Int, blockSize: Int) -> Bool {
        for pos in 0 ..< blockSize {
            let shardIndex = pos * plan.blocks + block
            if !hasDataShard(shardIndex) {
                return false
            }
        }
        return true
    }

    private mutating func recoverMissingBlock(block: Int, blockSize: Int) -> Bool {
        var dataHave: [Int: [UInt8]] = [:]
        dataHave.reserveCapacity(blockSize)
        slab.withUnsafeBytes { raw in
            guard let base = raw.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return }
            for pos in 0 ..< blockSize {
                let shardIndex = pos * plan.blocks + block
                guard hasDataShard(shardIndex),
                      let expectedLen = plan.expectedDataShardLength(index: shardIndex) else { continue }
                let offset = shardIndex * plan.shardSize
                dataHave[pos] = Array(UnsafeBufferPointer(start: base.advanced(by: offset), count: expectedLen))
            }
        }
        guard let recovered = ShardRebuild.rebuildBlock(
            blockSize: blockSize,
            shardSize: plan.shardSize,
            dataHave: dataHave,
            parityHave: block < parityByBlock.count ? parityByBlock[block] : [:]
        ) else {
            return false
        }
        let localPlan = plan
        let localBits = dataBits
        slab.withUnsafeMutableBytes { dst in
            guard let dstBase = dst.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return }
            for pos in 0 ..< blockSize {
                let shardIndex = pos * localPlan.blocks + block
                let hasShard = (localBits[shardIndex >> 6] & (1 << (shardIndex & 63))) != 0
                guard !hasShard,
                      let expectedLen = localPlan.expectedDataShardLength(index: shardIndex) else { continue }
                let offset = shardIndex * localPlan.shardSize
                recovered[pos].withUnsafeBufferPointer { src in
                    guard let srcBase = src.baseAddress else { return }
                    dstBase.advanced(by: offset).update(from: srcBase, count: min(expectedLen, src.count))
                }
            }
        }
        return true
    }

    func neededPerBlock() -> [UInt8] {
        (0 ..< plan.blocks).map { block in
            let needed = plan.blockDataCount(for: block)
            return UInt8(clamping: max(0, needed - blockReceivedCounts[block]))
        }
    }

    private func hasDataShard(_ shard: Int) -> Bool {
        (dataBits[shard >> 6] & (1 << (shard & 63))) != 0
    }

    private mutating func markDataShard(_ shard: Int) {
        dataBits[shard >> 6] |= 1 << (shard & 63)
    }
}
