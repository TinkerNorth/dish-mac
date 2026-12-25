// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.
//
// Cauchy Reed-Solomon parity generation and Gaussian-elimination block
// recovery over GF(2^8) (0x11D), verified against screen-v1.json.

import Foundation

/// Cauchy Reed-Solomon parity builder and block decoder.
public enum ShardRebuild {

    /// Compute one parity row over a block's data shards (short shards zero-padded to `shardSize`).
    public static func parityRow(dataShards: [[UInt8]], shardSize: Int, row: Int) -> [UInt8]? {
        guard !dataShards.isEmpty, shardSize > 0, row >= 0, row <= 255 - dataShards.count else {
            return nil
        }
        var out = [UInt8](repeating: 0, count: shardSize)
        for (position, shard) in dataShards.enumerated() {
            let coeff = GF256.parityCoefficient(row: row, position: position)
            GF256.mulAdd(dst: &out, src: shard, coefficient: coeff)
        }
        return out
    }

    /// Rebuild all `blockSize` data shards (each padded to `shardSize`) from any
    /// `blockSize` combined data + parity shards. Returns nil if insufficient.
    public static func rebuildBlock(
        blockSize: Int,
        shardSize: Int,
        dataHave: [Int: [UInt8]],
        parityHave: [Int: [UInt8]]
    ) -> [[UInt8]]? {
        guard blockSize >= 1, blockSize <= ScreenMediaConstants.maxBlockDataShards, shardSize > 0 else {
            return nil
        }
        var padded = [[UInt8]](repeating: [], count: blockSize)
        var missing: [Int] = []
        for position in 0 ..< blockSize {
            if let shard = dataHave[position] {
                padded[position] = padShard(shard, to: shardSize)
            } else {
                missing.append(position)
            }
        }
        if missing.isEmpty {
            return padded
        }
        let sortedRows = parityHave.keys.sorted()
        guard sortedRows.count >= missing.count else { return nil }
        let rows = Array(sortedRows.prefix(missing.count))

        var rhs = buildRhs(rows: rows, parityHave: parityHave, dataHave: padded, missing: missing, shardSize: shardSize)
        guard rhs.count == missing.count else { return nil }
        var matrix = rows.map { row in
            missing.map { position in GF256.parityCoefficient(row: row, position: position) }
        }
        guard eliminate(matrix: &matrix, rhs: &rhs) else { return nil }
        for (idx, position) in missing.enumerated() {
            padded[position] = rhs[idx]
        }
        return padded
    }

    /// Split a frame into its first-flight data and parity shards in wire order.
    public static func flightShards(
        frame: Data,
        shardLimit: Int,
        parityShards: Int
    ) -> (plan: ShardPlan, shards: [Data])? {
        guard let plan = ShardPlan(frameBytes: frame.count, shardLimit: shardLimit), parityShards >= 0 else {
            return nil
        }
        let dataSlices = cutFrame(frame, plan: plan)
        var byBlock = [[[UInt8]]](repeating: [], count: plan.blocks)
        for index in 0 ..< plan.dataShards {
            byBlock[index % plan.blocks].append(dataSlices[index])
        }
        var out: [Data] = dataSlices.map { Data($0) }
        out.reserveCapacity(plan.dataShards + parityShards)
        for parityIdx in 0 ..< parityShards {
            let block = parityIdx % plan.blocks
            let row = parityIdx / plan.blocks
            guard let parity = parityRow(dataShards: byBlock[block], shardSize: plan.shardSize, row: row) else {
                return nil
            }
            out.append(Data(parity))
        }
        return (plan, out)
    }

    /// Produce repair parity shards matching a `REPORT` GAP's `needed` counts.
    public static func repairShards(
        frame: Data,
        plan: ShardPlan,
        parityShards: Int,
        needed: [Int]
    ) -> [(shard: Int, block: Int, row: Int, bytes: Data)] {
        let dataSlices = cutFrame(frame, plan: plan)
        let counts = needed.isEmpty ? plan.blockData : needed
        var out: [(shard: Int, block: Int, row: Int, bytes: Data)] = []
        for block in 0 ..< plan.blocks {
            var blockShards: [[UInt8]] = []
            var idx = block
            while idx < plan.dataShards {
                blockShards.append(dataSlices[idx])
                idx += plan.blocks
            }
            let carried = parityShards > block ? ((parityShards - 1 - block) / plan.blocks) + 1 : 0
            let want = block < counts.count ? counts[block] : 0
            for row in carried ..< (carried + want) {
                guard let parity = parityRow(dataShards: blockShards, shardSize: plan.shardSize, row: row) else {
                    continue
                }
                out.append((plan.parityShardNumber(block: block, row: row), block, row, Data(parity)))
            }
        }
        return out
    }

    private static func cutFrame(_ frame: Data, plan: ShardPlan) -> [[UInt8]] {
        let raw = [UInt8](frame)
        var slices: [[UInt8]] = []
        slices.reserveCapacity(plan.dataShards)
        for index in 0 ..< plan.dataShards {
            let start = index * plan.shardSize
            let end = min(start + plan.shardSize, raw.count)
            slices.append(start < end ? Array(raw[start ..< end]) : [])
        }
        return slices
    }

    private static func padShard(_ shard: [UInt8], to shardSize: Int) -> [UInt8] {
        if shard.count == shardSize {
            return shard
        }
        if shard.count > shardSize {
            return Array(shard.prefix(shardSize))
        }
        var padded = shard
        padded.append(contentsOf: repeatElement(UInt8(0), count: shardSize - shard.count))
        return padded
    }

    private static func buildRhs(
        rows: [Int],
        parityHave: [Int: [UInt8]],
        dataHave: [[UInt8]],
        missing: [Int],
        shardSize: Int
    ) -> [[UInt8]] {
        let missingSet = Set(missing)
        var rhs: [[UInt8]] = []
        rhs.reserveCapacity(rows.count)
        for row in rows {
            guard let parity = parityHave[row], parity.count == shardSize else { return [] }
            var acc = parity
            for position in dataHave.indices where !missingSet.contains(position) {
                let coeff = GF256.parityCoefficient(row: row, position: position)
                GF256.mulAdd(dst: &acc, src: dataHave[position], coefficient: coeff)
            }
            rhs.append(acc)
        }
        return rhs
    }

    private static func eliminate(matrix: inout [[UInt8]], rhs: inout [[UInt8]]) -> Bool {
        let size = matrix.count
        for col in 0 ..< size {
            guard let pivot = (col ..< size).first(where: { matrix[$0][col] != 0 }) else {
                return false
            }
            if pivot != col {
                matrix.swapAt(col, pivot)
                rhs.swapAt(col, pivot)
            }
            let scale = GF256.inv(matrix[col][col])
            for idx in col ..< size {
                matrix[col][idx] = GF256.mul(scale, matrix[col][idx])
            }
            GF256.scaleInPlace(&rhs[col], coefficient: scale)
            for row in 0 ..< size where row != col {
                let factor = matrix[row][col]
                guard factor != 0 else { continue }
                for idx in col ..< size {
                    matrix[row][idx] ^= GF256.mul(factor, matrix[col][idx])
                }
                GF256.mulAdd(dst: &rhs[row], src: rhs[col], coefficient: factor)
            }
        }
        return true
    }
}
