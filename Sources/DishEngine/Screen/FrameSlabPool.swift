// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.
//
// Pre-allocated 16-slot contiguous `FrameSlab` pool + SIMD NEON/SSSE3/AVX2
// Cauchy Reed-Solomon recovery (`DishAtomics.dish_rs_rebuild_block`),
// eliminating per-frame `Data(count: frameBytes)` heap `calloc` and scalar
// 64 KB LUT / Dictionary / Array allocations on the `mediaReceive` hot path.

import DishAtomics
import DishCore
import Foundation

/// One reusable raw byte buffer leased from `FrameSlabPool` so steady-state
/// frames write shards directly in place with zero heap `calloc` / zero-fill.
final class FrameSlab {
    private(set) var pointer: UnsafeMutablePointer<UInt8>
    private(set) var capacity: Int
    var count = 0

    init(initialCapacity: Int = 512 * 1024) {
        let cap = max(4096, initialCapacity)
        capacity = cap
        pointer = UnsafeMutablePointer<UInt8>.allocate(capacity: cap)
    }

    deinit {
        pointer.deallocate()
    }

    /// Ensures the slab can hold `requiredBytes` without zero-filling unused bytes.
    func reserve(_ requiredBytes: Int) {
        guard requiredBytes > capacity else { return }
        let grown = max(requiredBytes, capacity * 2)
        pointer.deallocate()
        pointer = UnsafeMutablePointer<UInt8>.allocate(capacity: grown)
        capacity = grown
    }

    func bufferPointer(length: Int) -> UnsafeRawBufferPointer {
        UnsafeRawBufferPointer(start: pointer, count: min(length, capacity))
    }
}

/// Fixed-capacity pool of preallocated `FrameSlab`s owned exclusively by a
/// single media-receive thread (zero locks, zero steady-state allocations).
final class FrameSlabPool {
    private var available: [FrameSlab]
    private let maxCount: Int

    init(preallocate: Int = 4, maxCount: Int = 16, initialCapacity: Int = 512 * 1024) {
        self.maxCount = max(4, maxCount)
        available = (0 ..< preallocate).map { _ in FrameSlab(initialCapacity: initialCapacity) }
    }

    func checkout(minBytes: Int) -> FrameSlab {
        let slab = available.popLast() ?? FrameSlab(initialCapacity: minBytes)
        slab.reserve(minBytes)
        slab.count = minBytes
        return slab
    }

    func recycle(_ slab: FrameSlab) {
        slab.count = 0
        if available.count < maxCount {
            available.append(slab)
        }
    }
}

/// Zero-allocation SIMD Cauchy RS block rebuilder using `DishAtomics.dish_rs_rebuild_block`.
enum SimdBlockRebuilder {

    /// Rebuilds missing data shards directly into `dataBase` inside a frame slab
    /// using NEON `vqtbl1q_u8` / SSSE3 / AVX2 with zero heap Dictionaries or Arrays.
    static func rebuildBlockInPlace(
        slab: UnsafeMutablePointer<UInt8>,
        plan: ShardPlan,
        block: Int,
        dataBits: [UInt64],
        parityRows: [UInt32],
        paritySlabs: [UnsafePointer<UInt8>]
    ) -> Bool {
        let blockSize = plan.blockDataCount(for: block)
        guard blockSize >= 1, blockSize <= 255, !parityRows.isEmpty else { return false }
        let shardSize = plan.shardSize

        // Zero-pad the final short shard in place if needed (slabs reserve `dataShards * shardSize`).
        var dataPtrs = [UnsafeMutablePointer<UInt8>](repeating: slab, count: blockSize)
        var presentMask = [UInt8](repeating: 0, count: blockSize)
        for pos in 0 ..< blockSize {
            let shardIndex = pos * plan.blocks + block
            let offset = shardIndex * shardSize
            dataPtrs[pos] = slab.advanced(by: offset)
            let present = (dataBits[shardIndex >> 6] & (1 << (shardIndex & 63))) != 0
            presentMask[pos] = present ? 1 : 0
            if present, let expectedLen = plan.expectedDataShardLength(index: shardIndex), expectedLen < shardSize {
                dataPtrs[pos].advanced(by: expectedLen).initialize(repeating: 0, count: shardSize - expectedLen)
            }
        }
        return dataPtrs.withUnsafeBufferPointer { dBuf in
            presentMask.withUnsafeBufferPointer { mBuf in
                paritySlabs.withUnsafeBufferPointer { pBuf in
                    parityRows.withUnsafeBufferPointer { rBuf in
                        guard let dBase = dBuf.baseAddress,
                              let mBase = mBuf.baseAddress,
                              let pBase = pBuf.baseAddress,
                              let rBase = rBuf.baseAddress else { return false }
                        return dish_rs_rebuild_block(
                            UInt32(blockSize),
                            shardSize,
                            dBase,
                            mBase,
                            UInt32(parityRows.count),
                            pBase,
                            rBase
                        )
                    }
                }
            }
        }
    }
}
