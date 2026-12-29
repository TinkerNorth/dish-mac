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
        let cap = max(0, initialCapacity)
        capacity = cap
        pointer = UnsafeMutablePointer<UInt8>.allocate(capacity: max(1, cap))
    }

    deinit {
        pointer.deallocate()
    }

    /// Ensures the slab can hold `requiredBytes` without zero-filling unused bytes.
    func reserve(_ requiredBytes: Int) {
        guard requiredBytes > capacity else { return }
        let grown = max(requiredBytes, max(4096, capacity * 2))
        pointer.deallocate()
        pointer = UnsafeMutablePointer<UInt8>.allocate(capacity: grown)
        capacity = grown
    }

    /// Cold-reset-only shrink (`ERR-WIRE-16`): reclaims oversized burst slabs during
    /// stream teardown or session reset without EVER allocating/freeing on `mediaReceive`.
    func shrinkIfOversized(maxSteadyBytes: Int) {
        guard capacity > maxSteadyBytes, maxSteadyBytes > 0 else { return }
        pointer.deallocate()
        pointer = UnsafeMutablePointer<UInt8>.allocate(capacity: maxSteadyBytes)
        capacity = maxSteadyBytes
        count = 0
    }

    func bufferPointer(length: Int) -> UnsafeRawBufferPointer {
        UnsafeRawBufferPointer(start: pointer, count: min(length, capacity))
    }
}

/// Fixed-capacity pool of preallocated `FrameSlab`s owned exclusively by a
/// single media-receive thread (zero locks, zero steady-state allocations).
final class FrameSlabPool {
    static let steadyStateMaxSlabBytes = 512 * 1024

    private var available: [FrameSlab]
    private let maxCount: Int

    init(preallocate: Int = 4, maxCount: Int = 16, initialCapacity: Int = steadyStateMaxSlabBytes) {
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

    /// Cold-reset-only trim (`ERR-WIRE-16`): shrinks pooled slabs that grew past
    /// `steadyStateMaxSlabBytes` during a transient IDR spike. NEVER call mid-stream!
    func trimOversized(maxBytes: Int = steadyStateMaxSlabBytes) {
        for slab in available {
            slab.shrinkIfOversized(maxSteadyBytes: maxBytes)
        }
    }
}

/// Zero-allocation SIMD Cauchy RS block rebuilder using `DishAtomics.dish_rs_rebuild_block`.
enum SimdBlockRebuilder {

    /// Rebuilds missing data shards directly into `slab` using NEON `vqtbl1q_u8` /
    /// SSSE3 / AVX2 with zero heap Dictionaries or Arrays (`withUnsafeTemporaryAllocation`).
    static func rebuildBlockInPlace(
        slab: UnsafeMutablePointer<UInt8>,
        plan: ShardPlan,
        block: Int,
        dataBits: [UInt64],
        parityRows: [UInt32],
        parityBufferBase: UnsafePointer<UInt8>,
        parityOffsets: [Int]
    ) -> Bool {
        let blockSize = plan.blockDataCount(for: block)
        let parityCount = parityRows.count
        guard blockSize >= 1, blockSize <= 255, parityCount > 0, parityOffsets.count == parityCount else {
            return false
        }
        let shardSize = plan.shardSize
        return withUnsafeTemporaryAllocation(of: UnsafeMutablePointer<UInt8>.self, capacity: blockSize) { dBuf in
            withUnsafeTemporaryAllocation(of: UInt8.self, capacity: blockSize) { mBuf in
                withUnsafeTemporaryAllocation(of: UnsafePointer<UInt8>.self, capacity: parityCount) { pBuf in
                    for pos in 0 ..< blockSize {
                        let shardIndex = pos * plan.blocks + block
                        let ptr = slab.advanced(by: shardIndex * shardSize)
                        dBuf[pos] = ptr
                        let present = (dataBits[shardIndex >> 6] & (1 << (shardIndex & 63))) != 0
                        mBuf[pos] = present ? 1 : 0
                        if present, let expectedLen = plan.expectedDataShardLength(index: shardIndex), expectedLen < shardSize {
                            ptr.advanced(by: expectedLen).initialize(repeating: 0, count: shardSize - expectedLen)
                        }
                    }
                    for idx in 0 ..< parityCount {
                        pBuf[idx] = parityBufferBase.advanced(by: parityOffsets[idx])
                    }
                    return parityRows.withUnsafeBufferPointer { rBuf in
                        guard let dBase = dBuf.baseAddress,
                              let mBase = mBuf.baseAddress,
                              let pBase = pBuf.baseAddress,
                              let rBase = rBuf.baseAddress else { return false }
                        return dish_rs_rebuild_block(
                            UInt32(blockSize),
                            shardSize,
                            dBase,
                            mBase,
                            UInt32(parityCount),
                            pBase,
                            rBase
                        )
                    }
                }
            }
        }
    }
}
