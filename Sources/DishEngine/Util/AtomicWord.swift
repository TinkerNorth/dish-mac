// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishAtomics

/// A 64-bit word several threads read and write without a lock. It is a
/// view: the owner allocates the storage, keeps its address for the word's
/// whole life and frees it in its own `deinit`.
package struct AtomicWord: @unchecked Sendable {
    let address: UnsafeMutablePointer<Int64>

    /// One word of fresh storage, holding `initial`.
    package static func allocate(_ initial: Int64 = 0) -> AtomicWord {
        let address = UnsafeMutablePointer<Int64>.allocate(capacity: 1)
        address.initialize(to: initial)
        return AtomicWord(address: address)
    }

    /// One 128-byte cache-line-aligned word (prevents Apple Silicon false sharing).
    package static func allocatePadded(_ initial: Int64 = 0) -> AtomicWord {
        AtomicWord(address: dish_atomic_alloc_padded(initial))
    }

    package func deallocate() {
        address.deallocate()
    }

    package func deallocatePadded() {
        dish_atomic_free_padded(address)
    }

    /// Acquire: what the storing thread wrote before its store is visible.
    package func load() -> Int64 {
        dish_atomic_load(address)
    }

    package func loadRelaxed() -> Int64 {
        dish_atomic_load_relaxed(address)
    }

    /// Sequentially consistent load (`LDAR` on ARM64, never `LDAPR`).
    package func loadSeqCst() -> Int64 {
        dish_atomic_load_seq_cst(address)
    }

    /// Release: everything written before it is visible to an acquiring load.
    package func store(_ value: Int64) {
        dish_atomic_store(address, value)
    }

    package func storeRelaxed(_ value: Int64) {
        dish_atomic_store_relaxed(address, value)
    }

    /// Sequentially consistent store (`STLR` on ARM64, `xchg`/`mfence` on x86-64).
    package func storeSeqCst(_ value: Int64) {
        dish_atomic_store_seq_cst(address, value)
    }

    /// The value before the add.
    @discardableResult
    package func fetchAdd(_ delta: Int64) -> Int64 {
        dish_atomic_fetch_add(address, delta)
    }

    @discardableResult
    package func fetchAddRelaxed(_ delta: Int64) -> Int64 {
        dish_atomic_fetch_add_relaxed(address, delta)
    }

    /// The value before the store.
    package func exchange(_ value: Int64) -> Int64 {
        dish_atomic_exchange(address, value)
    }

    /// Stores `desired` only while the word holds `expected`.
    package func compareExchange(expected: Int64, desired: Int64) -> Bool {
        dish_atomic_compare_exchange(address, expected, desired)
    }

    /// Sequentially consistent CAS on success, relaxed on failure.
    package func compareExchangeSeqCst(expected: Int64, desired: Int64) -> Bool {
        dish_atomic_compare_exchange_seq_cst(address, expected, desired)
    }
}

/// Zeroes `count` bytes at `pointer` via volatile writes + compiler barrier.
func secureZero(_ pointer: UnsafeMutableRawPointer, count: Int) {
    guard count > 0 else { return }
    dish_secure_zero(pointer, count)
}

/// Orders the loads before it ahead of every load and store after it: a
/// seqlock reader's fence between its field loads and its second sequence load.
func atomicFenceAcquire() {
    dish_atomic_fence_acquire()
}

/// Orders the loads and stores before it ahead of every store after it: a
/// seqlock writer's fence between its odd sequence and its field stores.
func atomicFenceRelease() {
    dish_atomic_fence_release()
}

/// Full sequential-consistency memory fence for Dekker store-load ordering
/// between a producer's slot publish and sleep-flag check (and the consumer's
/// sleep-flag store and ring/mail recheck).
func atomicFenceSeqCst() {
    dish_atomic_fence_seq_cst()
}
