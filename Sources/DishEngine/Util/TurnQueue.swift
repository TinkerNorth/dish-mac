// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Darwin
import DishAtomics

/// Cache line size on Apple Silicon (`hw.cachelinesize == 128`, a multiple of
/// x86-64's 64-byte line so 128-byte separation eliminates false sharing on
/// both architectures).
let turnQueueCacheLineBytes = 128

/// Bounded MPSC ring contract required by `TurnQueue`.
protocol TurnRing: AnyObject {
    associatedtype Slot
    var ringCapacity: Int { get }
    func push(_ fill: (Slot) -> Void) -> Bool
    func consume(_ takeOut: (Slot) -> Void) -> Bool
    /// True when the oldest unconsumed slot is not yet published.
    /// Must inspect the oldest slot's sequence (`seq != dequeuePos + 1`),
    /// never `enqueuePos == dequeuePos`.
    func isEmpty() -> Bool
}

/// Many threads leave items in a ring and one at a time takes them out:
/// whichever finds the turn free. Nobody waits for it. A thread that finds it
/// taken returns at once, because the holder inspects `ring.isEmpty()` once
/// more after giving the turn back.
///
/// The turn word is ONLY ever exchanged with `__ATOMIC_ACQ_REL`, never stored.
/// Every exchange therefore forms a single Release-Sequence happens-before
/// chain across both ARM64 (`SWPAL` / `LDAXR`+`STLXR`) and x86-64 (`xchg`),
/// preventing `STLR -> LDAPR` or TSO Store-Load reordering from stranding items.
final class TurnQueue<Ring: TurnRing>: @unchecked Sendable {

    let ring: Ring
    private let takenStorage: UnsafeMutableRawPointer
    private let taken: AtomicWord

    init(ring: Ring) {
        self.ring = ring
        let storage = UnsafeMutableRawPointer.allocate(
            byteCount: turnQueueCacheLineBytes,
            alignment: turnQueueCacheLineBytes
        )
        storage.initializeMemory(as: UInt8.self, repeating: 0, count: turnQueueCacheLineBytes)
        takenStorage = storage
        taken = AtomicWord(address: storage.assumingMemoryBound(to: Int64.self))
    }

    deinit {
        takenStorage.deallocate()
    }

    /// Address of the 128-byte-padded turn word, exposed for cache-line tests.
    var takenWordAddress: UInt {
        UInt(bitPattern: takenStorage)
    }

    /// Writes an item into the ring; returns false when the ring is full.
    /// Caller must follow with `takeTurn(most:takeOut:)` or semaphore hand-off.
    func leave(_ fill: (Ring.Slot) -> Void) -> Bool {
        ring.push(fill)
    }

    /// Takes out up to `most` ready items, oldest first, unless another thread
    /// holds the turn. Returns false when stopped at `most` with more ready
    /// items remaining (caller must hand off to the background sender thread).
    func takeTurn(most: Int, takeOut: (Ring.Slot) -> Void) -> Bool {
        var out = 0
        while taken.exchange(1) == 0 {
            while out < most, ring.consume(takeOut) {
                out += 1
            }
            _ = taken.exchange(0)
            if ring.isEmpty() {
                return true
            }
            if out == most {
                return false
            }
        }
        return true
    }

    /// Cold-path exclusive access: waits for the turn, runs `change(ring)`,
    /// gives the turn back via `acq_rel` exchange, and automatically drains up
    /// to `most` items left meanwhile so no caller can forget `takeTurn`.
    func alone(
        change: (Ring) -> Void,
        most: Int,
        takeOut: (Ring.Slot) -> Void
    ) -> Bool {
        while taken.exchange(1) != 0 {
            sched_yield()
        }
        change(ring)
        _ = taken.exchange(0)
        if ring.isEmpty() {
            return true
        }
        return takeTurn(most: most, takeOut: takeOut)
    }
}

/// Generic cache-line-aligned Vyukov MPSC ring for unit and concurrency tests.
/// Each cell is 128-byte aligned and `enqueuePos` / `dequeuePos` live on
/// separate 128-byte cache lines disjoint from `cells` storage.
final class MpscRing<Element>: TurnRing, @unchecked Sendable {

    let ringCapacity: Int
    private let mask: Int64
    private let cellStride: Int
    private let valueOffset: Int
    private let cells: UnsafeMutableRawPointer
    private let cursorStorage: UnsafeMutableRawPointer
    private let enqueuePos: AtomicWord
    private let dequeuePos: AtomicWord

    init(capacity: Int, initial: Element) {
        let clamped = nextPowerOfTwo(max(2, capacity))
        ringCapacity = clamped
        mask = Int64(clamped - 1)
        let elemAlign = max(MemoryLayout<Element>.alignment, MemoryLayout<Int64>.alignment)
        let offset = alignUp(MemoryLayout<Int64>.size, to: elemAlign)
        valueOffset = offset
        cellStride = alignUp(offset + MemoryLayout<Element>.stride, to: turnQueueCacheLineBytes)

        let rawCells = UnsafeMutableRawPointer.allocate(
            byteCount: clamped * cellStride,
            alignment: turnQueueCacheLineBytes
        )
        for index in 0 ..< clamped {
            let cell = rawCells.advanced(by: index * cellStride)
            cell.assumingMemoryBound(to: Int64.self).initialize(to: Int64(index))
            cell.advanced(by: offset).assumingMemoryBound(to: Element.self).initialize(to: initial)
        }
        cells = rawCells

        let cursors = UnsafeMutableRawPointer.allocate(
            byteCount: turnQueueCacheLineBytes * 2,
            alignment: turnQueueCacheLineBytes
        )
        cursors.initializeMemory(as: UInt8.self, repeating: 0, count: turnQueueCacheLineBytes * 2)
        cursorStorage = cursors
        enqueuePos = AtomicWord(address: cursors.assumingMemoryBound(to: Int64.self))
        dequeuePos = AtomicWord(address: cursors.advanced(by: turnQueueCacheLineBytes).assumingMemoryBound(to: Int64.self))
    }

    deinit {
        for index in 0 ..< ringCapacity {
            let valuePtr = cells.advanced(by: index * cellStride + valueOffset).assumingMemoryBound(to: Element.self)
            valuePtr.deinitialize(count: 1)
        }
        cells.deallocate()
        cursorStorage.deallocate()
    }

    func push(_ fill: (UnsafeMutablePointer<Element>) -> Void) -> Bool {
        var pos = enqueuePos.loadRelaxed()
        while true {
            let cell = cells.advanced(by: Int(pos & mask) * cellStride)
            let seqWord = AtomicWord(address: cell.assumingMemoryBound(to: Int64.self))
            let lag = seqWord.load() &- pos
            if lag == 0 {
                if enqueuePos.compareExchangeSeqCst(expected: pos, desired: pos &+ 1) {
                    fill(cell.advanced(by: valueOffset).assumingMemoryBound(to: Element.self))
                    seqWord.storeSeqCst(pos &+ 1)
                    return true
                }
                pos = enqueuePos.loadRelaxed()
            } else if lag < 0 {
                return false
            } else {
                pos = enqueuePos.loadRelaxed()
            }
        }
    }

    func consume(_ takeOut: (UnsafeMutablePointer<Element>) -> Void) -> Bool {
        let pos = dequeuePos.loadRelaxed()
        let cell = cells.advanced(by: Int(pos & mask) * cellStride)
        let seqWord = AtomicWord(address: cell.assumingMemoryBound(to: Int64.self))
        guard seqWord.load() == pos &+ 1 else { return false }
        takeOut(cell.advanced(by: valueOffset).assumingMemoryBound(to: Element.self))
        seqWord.store(pos &+ Int64(ringCapacity))
        dequeuePos.store(pos &+ 1)
        return true
    }

    func isEmpty() -> Bool {
        let pos = dequeuePos.loadRelaxed()
        let cell = cells.advanced(by: Int(pos & mask) * cellStride)
        return AtomicWord(address: cell.assumingMemoryBound(to: Int64.self)).loadSeqCst() != pos &+ 1
    }
}

func nextPowerOfTwo(_ value: Int) -> Int {
    var power = 1
    while power < value {
        power <<= 1
    }
    return power
}

func alignUp(_ value: Int, to alignment: Int) -> Int {
    let remainder = value % alignment
    return remainder == 0 ? value : value + (alignment - remainder)
}
