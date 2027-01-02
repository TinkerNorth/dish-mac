// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishAtomics
import DishCore
import Foundation

/// View over one 128-byte-aligned unified cell inside `DatagramRing`.
/// Layout (1536 bytes = 12 * 128 B):
///   - `0..<8`     : `sequence` (`Int64` atomic)
///   - `8..<12`    : `session` (`UInt32`)
///   - `12..<14`   : `msgType` (`UInt16`)
///   - `14..<16`   : `innerCount` (`UInt16`)
///   - `16..<1516` : `datagram` (`token(4) | counter(4) | inner | tag(16)`)
///   - `1516..<1536`: trailing padding to 128-byte boundary
/// Hot controller packets (57–61 B total incl. sequence/metadata) sit inside the
/// first 64 bytes (and single 128-byte Apple Silicon cache line) of the cell.
struct DatagramSlot {
    static let sessionOffset = 8
    static let msgTypeOffset = 12
    static let innerCountOffset = 14
    static let datagramOffset = 16
    static let cellStride = alignUp(datagramOffset + ProtocolConstants.udpDatagramMaxBytes, to: turnQueueCacheLineBytes)

    let cell: UnsafeMutableRawPointer

    var session: UInt32 {
        get { cell.load(fromByteOffset: Self.sessionOffset, as: UInt32.self) }
        nonmutating set { cell.storeBytes(of: newValue, toByteOffset: Self.sessionOffset, as: UInt32.self) }
    }

    var msgType: UInt16 {
        get { cell.load(fromByteOffset: Self.msgTypeOffset, as: UInt16.self) }
        nonmutating set { cell.storeBytes(of: newValue, toByteOffset: Self.msgTypeOffset, as: UInt16.self) }
    }

    var innerCount: UInt16 {
        get { cell.load(fromByteOffset: Self.innerCountOffset, as: UInt16.self) }
        nonmutating set { cell.storeBytes(of: newValue, toByteOffset: Self.innerCountOffset, as: UInt16.self) }
    }

    var datagramBase: UnsafeMutableRawPointer {
        cell.advanced(by: Self.datagramOffset)
    }
}

/// Flat 128-byte-aligned unified-cell Vyukov MPSC ring for outbound datagrams.
/// Default capacity 256 × 1536 B = 384 KiB (avoids 3 MiB dTLB thrash), with
/// `enqueuePos` and `dequeuePos` on strictly disjoint 128-byte cache lines.
final class DatagramRing: TurnRing, @unchecked Sendable {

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
        let totalBytes = clamped * DatagramSlot.cellStride
        let rawCells = UnsafeMutableRawPointer.allocate(byteCount: totalBytes, alignment: turnQueueCacheLineBytes)
        let cellTail = DatagramSlot.cellStride - MemoryLayout<Int64>.size
        for index in 0 ..< clamped {
            let cell = rawCells.advanced(by: index * DatagramSlot.cellStride)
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
        secureZero(cells, count: ringCapacity * DatagramSlot.cellStride)
    }

    func push(_ fill: (DatagramSlot) -> Void) -> Bool {
        var pos = enqueuePos.loadRelaxed()
        while true {
            let cell = cells.advanced(by: Int(pos & mask) * DatagramSlot.cellStride)
            let seqWord = AtomicWord(address: cell.assumingMemoryBound(to: Int64.self))
            let lag = seqWord.load() &- pos
            if lag == 0 {
                if enqueuePos.compareExchangeSeqCst(expected: pos, desired: pos &+ 1) {
                    fill(DatagramSlot(cell: cell))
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

    func consume(_ takeOut: (DatagramSlot) -> Void) -> Bool {
        let pos = dequeuePos.loadRelaxed()
        let cell = cells.advanced(by: Int(pos & mask) * DatagramSlot.cellStride)
        let seqWord = AtomicWord(address: cell.assumingMemoryBound(to: Int64.self))
        guard seqWord.load() == pos &+ 1 else { return false }
        takeOut(DatagramSlot(cell: cell))
        seqWord.store(pos &+ Int64(ringCapacity))
        dequeuePos.store(pos &+ 1)
        return true
    }

    func isEmpty() -> Bool {
        let pos = dequeuePos.loadRelaxed()
        let cell = cells.advanced(by: Int(pos & mask) * DatagramSlot.cellStride)
        return AtomicWord(address: cell.assumingMemoryBound(to: Int64.self)).loadSeqCst() != pos &+ 1
    }
}
