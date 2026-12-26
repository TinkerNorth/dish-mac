// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.
//
// Per-frame shard buffer and RS / loss-free reassembly state for `FrameStore`.

import Foundation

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
    let isHdr10: Bool
    let plan: ShardPlan
    let firstArrivalUs: UInt64
    let sendTimeUs: UInt32
    let captureAgeUs: UInt32
    var capture10us: UInt16
    var encode10us: UInt16
    var blocks: [BlockState]
    var packetsAccepted = 0
    var completeArrivalUs: UInt64?
    var assembledData: Data?
    var overdueSinceUs: UInt64?

    var isComplete: Bool {
        assembledData != nil
    }

    mutating func mergeStageTimings(capture10us: UInt16, encode10us: UInt16) {
        if self.capture10us == 0, capture10us > 0 {
            self.capture10us = capture10us
        }
        if self.encode10us == 0, encode10us > 0 {
            self.encode10us = encode10us
        }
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
        let raw: Data? = if blocks.allSatisfy({ $0.dataHave.count == $0.dataCount }) {
            assembleLossFree()
        } else {
            assembleWithParity()
        }
        guard let raw, raw.count == plan.frameBytes else { return false }
        assembledData = raw
        completeArrivalUs = nowUs
        return true
    }

    private func assembleLossFree() -> Data? {
        var raw = Data(capacity: plan.frameBytes)
        for shardIndex in 0 ..< plan.dataShards {
            let blockIdx = shardIndex % plan.blocks
            let pos = shardIndex / plan.blocks
            guard let shardBytes = blocks[blockIdx].dataHave[pos] else { return nil }
            let take = min(shardBytes.count, plan.frameBytes - raw.count)
            if take > 0 {
                raw.append(contentsOf: shardBytes.prefix(take))
            }
        }
        return raw
    }

    private func assembleWithParity() -> Data? {
        var rebuiltBlocks: [[[UInt8]]] = []
        rebuiltBlocks.reserveCapacity(plan.blocks)
        for block in blocks {
            guard let recovered = ShardRebuild.rebuildBlock(
                blockSize: block.dataCount,
                shardSize: plan.shardSize,
                dataHave: block.dataHave,
                parityHave: block.parityHave
            ) else {
                return nil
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
        return raw
    }

    func neededPerBlock() -> [UInt8] {
        blocks.map { UInt8(clamping: $0.missingCount) }
    }
}
