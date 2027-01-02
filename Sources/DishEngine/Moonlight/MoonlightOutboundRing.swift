// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishAtomics
import DishCore
import Foundation

/// View over one 128-byte-aligned unified cell inside `MoonlightOutboundRing`.
/// Layout (256 bytes = 2 * 128 B Apple Silicon cache lines):
///   - `0..<8`     : `sequence` (`Int64` atomic, SE-0107 bound to `Int64`)
///   - `8..<12`    : `session` (`UInt32`)
///   - `12`        : `kind` (`UInt8`: `0` single packet, `1` atomic weight-2 replug pair)
///   - `13`        : `firstLength` (`UInt8`, `<= 96`)
///   - `14`        : `secondLength` (`UInt8`, `<= 96`)
///   - `15`        : reserved padding
///   - `16..<112`  : `firstPayload` (96 B; hot 38 B `CONTROLLER_MULTI` sits in `16..<54` <= 64 B)
///   - `112..<208` : `secondPayload` (96 B; arrival packet for atomic `Replug`)
///   - `208..<256` : trailing padding to 128-byte boundary
struct MoonlightOutboundSlot {
    static let kindSingle: UInt8 = 0
    static let kindReplugPair: UInt8 = 1

    static let sessionOffset = 8
    static let kindOffset = 12
    static let firstLengthOffset = 13
    static let secondLengthOffset = 14
    static let firstPayloadOffset = 16
    static let maxPayloadBytes = 96
    static let secondPayloadOffset = firstPayloadOffset + maxPayloadBytes
    static let cellStride = alignUp(secondPayloadOffset + maxPayloadBytes, to: turnQueueCacheLineBytes)

    let cell: UnsafeMutableRawPointer

    var session: UInt32 {
        get { cell.load(fromByteOffset: Self.sessionOffset, as: UInt32.self) }
        nonmutating set { cell.storeBytes(of: newValue, toByteOffset: Self.sessionOffset, as: UInt32.self) }
    }

    var kind: UInt8 {
        get { cell.load(fromByteOffset: Self.kindOffset, as: UInt8.self) }
        nonmutating set { cell.storeBytes(of: newValue, toByteOffset: Self.kindOffset, as: UInt8.self) }
    }

    var firstLength: UInt8 {
        get { cell.load(fromByteOffset: Self.firstLengthOffset, as: UInt8.self) }
        nonmutating set { cell.storeBytes(of: newValue, toByteOffset: Self.firstLengthOffset, as: UInt8.self) }
    }

    var secondLength: UInt8 {
        get { cell.load(fromByteOffset: Self.secondLengthOffset, as: UInt8.self) }
        nonmutating set { cell.storeBytes(of: newValue, toByteOffset: Self.secondLengthOffset, as: UInt8.self) }
    }

    var firstPayloadBuffer: UnsafeMutableRawBufferPointer {
        UnsafeMutableRawBufferPointer(start: cell.advanced(by: Self.firstPayloadOffset), count: Self.maxPayloadBytes)
    }

    var secondPayloadBuffer: UnsafeMutableRawBufferPointer {
        UnsafeMutableRawBufferPointer(start: cell.advanced(by: Self.secondPayloadOffset), count: Self.maxPayloadBytes)
    }

    var firstPayloadReadBuffer: UnsafeRawBufferPointer {
        UnsafeRawBufferPointer(start: cell.advanced(by: Self.firstPayloadOffset), count: Int(firstLength))
    }

    var secondPayloadReadBuffer: UnsafeRawBufferPointer {
        UnsafeRawBufferPointer(start: cell.advanced(by: Self.secondPayloadOffset), count: Int(secondLength))
    }
}

/// Flat 128-byte-aligned unified-cell Vyukov MPSC ring for outbound Moonlight
/// control plaintexts. Default capacity 256 × 256 B = 64 KiB, with `enqueuePos`
/// and `dequeuePos` on strictly disjoint 128-byte cache lines.
final class MoonlightOutboundRing: TurnRing, @unchecked Sendable {

    let ringCapacity: Int
    private let mask: Int64
    private let cells: UnsafeMutableRawPointer
    private let cursorStorage: UnsafeMutableRawPointer
    private let enqueuePos: AtomicWord
    private let dequeuePos: AtomicWord

    init(capacity: Int) {
        let clamped = nextPowerOfTwo(max(4, capacity))
        ringCapacity = clamped
        mask = Int64(clamped - 1)
        let totalBytes = clamped * MoonlightOutboundSlot.cellStride
        let rawCells = UnsafeMutableRawPointer.allocate(byteCount: totalBytes, alignment: turnQueueCacheLineBytes)
        let cellTail = MoonlightOutboundSlot.cellStride - MemoryLayout<Int64>.size
        for index in 0 ..< clamped {
            let cell = rawCells.advanced(by: index * MoonlightOutboundSlot.cellStride)
            _ = cell.initializeMemory(as: Int64.self, repeating: Int64(index), count: 1)
            cell.advanced(by: MemoryLayout<Int64>.size).initializeMemory(as: UInt8.self, repeating: 0, count: cellTail)
        }
        cells = rawCells

        let cursors = UnsafeMutableRawPointer.allocate(
            byteCount: turnQueueCacheLineBytes * 2,
            alignment: turnQueueCacheLineBytes
        )
        let cursorTail = turnQueueCacheLineBytes - MemoryLayout<Int64>.size
        let enqPtr = cursors.initializeMemory(as: Int64.self, repeating: 0, count: 1)
        cursors.advanced(by: MemoryLayout<Int64>.size).initializeMemory(as: UInt8.self, repeating: 0, count: cursorTail)
        let deqBase = cursors.advanced(by: turnQueueCacheLineBytes)
        let deqPtr = deqBase.initializeMemory(as: Int64.self, repeating: 0, count: 1)
        deqBase.advanced(by: MemoryLayout<Int64>.size).initializeMemory(as: UInt8.self, repeating: 0, count: cursorTail)
        cursorStorage = cursors
        enqueuePos = AtomicWord(address: enqPtr)
        dequeuePos = AtomicWord(address: deqPtr)
    }

    deinit {
        zeroAllCells()
        cells.deallocate()
        cursorStorage.deallocate()
    }

    var cellsBaseAddress: UInt {
        UInt(bitPattern: cells)
    }

    var enqueueWordAddress: UInt {
        UInt(bitPattern: cursorStorage)
    }

    var dequeueWordAddress: UInt {
        UInt(bitPattern: cursorStorage.advanced(by: turnQueueCacheLineBytes))
    }

    func zeroAllCells() {
        secureZero(cells, count: ringCapacity * MoonlightOutboundSlot.cellStride)
    }

    func push(_ fill: (MoonlightOutboundSlot) -> Void) -> Bool {
        var pos = enqueuePos.loadRelaxed()
        while true {
            let cell = cells.advanced(by: Int(pos & mask) * MoonlightOutboundSlot.cellStride)
            let seqWord = AtomicWord(address: cell.assumingMemoryBound(to: Int64.self))
            let lag = seqWord.load() &- pos
            if lag == 0 {
                if enqueuePos.compareExchangeSeqCst(expected: pos, desired: pos &+ 1) {
                    fill(MoonlightOutboundSlot(cell: cell))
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

    func consume(_ takeOut: (MoonlightOutboundSlot) -> Void) -> Bool {
        let pos = dequeuePos.loadRelaxed()
        let cell = cells.advanced(by: Int(pos & mask) * MoonlightOutboundSlot.cellStride)
        let seqWord = AtomicWord(address: cell.assumingMemoryBound(to: Int64.self))
        guard seqWord.load() == pos &+ 1 else { return false }
        takeOut(MoonlightOutboundSlot(cell: cell))
        seqWord.store(pos &+ Int64(ringCapacity))
        dequeuePos.store(pos &+ 1)
        return true
    }

    func isEmpty() -> Bool {
        let pos = dequeuePos.loadRelaxed()
        let cell = cells.advanced(by: Int(pos & mask) * MoonlightOutboundSlot.cellStride)
        return AtomicWord(address: cell.assumingMemoryBound(to: Int64.self)).loadSeqCst() != pos &+ 1
    }
}
