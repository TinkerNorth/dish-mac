// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.
//
// Frame-to-shard and shard-to-block layout for protocol-6 video flights
// (satellite/docs/contract.md §Frames, shards and parity).

import Foundation

/// Exact shard and RS-block layout for one video frame.
/// Pure scalar struct (zero heap allocations on construction).
public struct ShardPlan: Equatable, Sendable {
    public let frameBytes: Int
    public let dataShards: Int
    public let shardSize: Int
    public let blocks: Int

    /// Number of data shards in RS block `block` (`0 <= block < blocks`), computed in O(1).
    public func blockDataCount(for block: Int) -> Int {
        guard block >= 0, block < blocks else { return 0 }
        return (dataShards - block + blocks - 1) / blocks
    }

    /// Data-shard count per RS block (convenience array for inspection and tests).
    public var blockData: [Int] {
        (0 ..< blocks).map { blockDataCount(for: $0) }
    }

    /// Sender-side plan from `frameBytes` and `shardLimit` (1,140 or 1,412).
    public init?(frameBytes: Int, shardLimit: Int) {
        guard frameBytes > 0, shardLimit > 0 else { return nil }
        let dataShards = (frameBytes + shardLimit - 1) / shardLimit
        self.init(frameBytes: frameBytes, dataShards: dataShards)
    }

    /// Receiver-side plan from `frameBytes` and `dataShards` carried on `VIDEO`.
    public init?(frameBytes: Int, dataShards: Int) {
        guard frameBytes > 0,
              dataShards >= 1,
              dataShards <= ScreenMediaConstants.maxDataShards else
        {
            return nil
        }
        let shardSize = (frameBytes + dataShards - 1) / dataShards
        guard shardSize > 0,
              shardSize <= ScreenMediaConstants.shardLimitProbed,
              (dataShards - 1) * shardSize < frameBytes else
        {
            return nil
        }
        let blocks = (dataShards + ScreenMediaConstants.maxBlockDataShards - 1) / ScreenMediaConstants.maxBlockDataShards
        self.frameBytes = frameBytes
        self.dataShards = dataShards
        self.shardSize = shardSize
        self.blocks = blocks
    }

    /// Expected wire byte length of data shard `index` (`0 <= index < dataShards`).
    public func expectedDataShardLength(index: Int) -> Int? {
        guard index >= 0, index < dataShards else { return nil }
        let offset = index * shardSize
        guard offset < frameBytes else { return nil }
        return min(shardSize, frameBytes - offset)
    }

    /// True when `shard` index and wire `payloadBytes` fit this plan.
    public func isValidShard(_ shard: Int, payloadBytes: Int) -> Bool {
        guard shard >= 0 else { return false }
        if shard < dataShards {
            return expectedDataShardLength(index: shard) == payloadBytes
        }
        return payloadBytes == shardSize && blockAndRow(forParityShard: shard) != nil
    }

    /// Map data shard index `i` to `(block: i % B, position: i / B)`.
    public func blockAndPosition(forDataShard index: Int) -> (block: Int, position: Int)? {
        guard index >= 0, index < dataShards else { return nil }
        return (index % blocks, index / blocks)
    }

    /// Map parity shard index `shard >= dataShards` to `(block, row)` if valid for that block.
    public func blockAndRow(forParityShard shard: Int) -> (block: Int, row: Int)? {
        guard shard >= dataShards else { return nil }
        let parityIndex = shard - dataShards
        let block = parityIndex % blocks
        let row = parityIndex / blocks
        let maxRow = 255 - blockDataCount(for: block)
        guard row <= maxRow else { return nil }
        return (block, row)
    }

    /// Wire shard number for data `(block, position)`.
    public func dataShardNumber(block: Int, position: Int) -> Int {
        position * blocks + block
    }

    /// Wire shard number for parity `(block, row)`: `K + row * B + block`.
    public func parityShardNumber(block: Int, row: Int) -> Int {
        dataShards + row * blocks + block
    }
}
