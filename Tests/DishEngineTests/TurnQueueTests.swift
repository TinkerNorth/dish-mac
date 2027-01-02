// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import Foundation
import XCTest
@testable import DishEngine

/// Protocol, cache-line layout, and concurrency verification for `TurnQueue`,
/// `MpscRing`, and `DatagramRing`.
final class TurnQueueTests: XCTestCase {

    private static let noLimit = 1000

    func testAnItemLeftWhileNobodyHasTheTurnIsTakenOutByTheCaller() {
        let queue = TurnQueue(ring: MpscRing<Int>(capacity: 8, initial: 0))
        var out: [Int] = []
        XCTAssertTrue(queue.leave { $0.pointee = 1 })
        XCTAssertTrue(queue.takeTurn(most: Self.noLimit) { out.append($0.pointee) })
        XCTAssertEqual(out, [1])
    }

    func testAThreadFindingTheTurnTakenReturnsWithoutWaitingAndTheHolderDrainsItsItem() {
        let queue = TurnQueue(ring: MpscRing<Int>(capacity: 8, initial: 0))
        var outByFirst: [Int] = []
        var outBySecond: [Int] = []
        XCTAssertTrue(queue.leave { $0.pointee = 1 })
        let done = queue.takeTurn(most: Self.noLimit) { item in
            let value = item.pointee
            outByFirst.append(value)
            if value == 1 {
                XCTAssertTrue(queue.leave { $0.pointee = 2 })
                XCTAssertTrue(queue.takeTurn(most: Self.noLimit) { outBySecond.append($0.pointee) })
            }
        }
        XCTAssertTrue(done)
        XCTAssertEqual(outByFirst, [1, 2])
        XCTAssertEqual(outBySecond, [])
    }

    func testAnItemLeftAfterTheLastLookBeforeReleaseIsTakenOutToo() {
        let ring = LateArrivalRing()
        let queue = TurnQueue(ring: ring)
        var outByFirst: [Int] = []
        var outBySecond: [Int] = []
        let secondThread = {
            XCTAssertTrue(queue.leave { slot in
                slot.pointee = LateArrivalItem(value: 2, followedBy: nil)
            })
            XCTAssertTrue(queue.takeTurn(most: Self.noLimit) { outBySecond.append($0.pointee.value) })
        }
        XCTAssertTrue(queue.leave { slot in
            slot.pointee = LateArrivalItem(value: 1, followedBy: secondThread)
        })
        XCTAssertTrue(queue.takeTurn(most: Self.noLimit) { outByFirst.append($0.pointee.value) })
        XCTAssertEqual(outBySecond, [])
        XCTAssertEqual(outByFirst, [1, 2])
    }

    func testHalfWrittenCellKeepsNobodyWaitingAndNextTurnDrainsBoth() {
        let queue = TurnQueue(ring: MpscRing<Int>(capacity: 8, initial: 0))
        var out: [Int] = []
        XCTAssertTrue(queue.leave { firstSlot in
            XCTAssertTrue(queue.leave { $0.pointee = 2 })
            XCTAssertTrue(queue.takeTurn(most: Self.noLimit) { out.append($0.pointee) })
            XCTAssertEqual(out, [], "item 2 behind an unpublished slot 1 must not spin or block")
            firstSlot.pointee = 1
        })
        XCTAssertTrue(queue.takeTurn(most: Self.noLimit) { out.append($0.pointee) })
        XCTAssertEqual(out, [1, 2])
    }

    func testTakeTurnRespectsMostLimitAndSignalsRemainingItems() {
        let queue = TurnQueue(ring: MpscRing<Int>(capacity: 8, initial: 0))
        for value in 1 ... 5 {
            XCTAssertTrue(queue.leave { $0.pointee = value })
        }
        var out: [Int] = []
        XCTAssertFalse(queue.takeTurn(most: 3) { out.append($0.pointee) })
        XCTAssertEqual(out, [1, 2, 3])
        XCTAssertTrue(queue.takeTurn(most: 2) { out.append($0.pointee) })
        XCTAssertEqual(out, [1, 2, 3, 4, 5])
    }

    func testLimitHoldsAcrossMultipleReacquisitionsWithinOneTakeTurn() {
        let ring = LateArrivalRing()
        let queue = TurnQueue(ring: ring)
        var out: [Int] = []
        let pushMore = {
            for value in 2 ... 4 {
                XCTAssertTrue(queue.leave { slot in
                    slot.pointee = LateArrivalItem(value: value, followedBy: nil)
                })
            }
        }
        XCTAssertTrue(queue.leave { slot in
            slot.pointee = LateArrivalItem(value: 1, followedBy: pushMore)
        })
        XCTAssertFalse(queue.takeTurn(most: 3) { out.append($0.pointee.value) })
        XCTAssertEqual(out, [1, 2, 3])
        XCTAssertTrue(queue.takeTurn(most: 3) { out.append($0.pointee.value) })
        XCTAssertEqual(out, [1, 2, 3, 4])
    }

    func testAloneRunsExclusivelyAndAutomaticallyDrainsItemsLeftMeanwhile() {
        let queue = TurnQueue(ring: MpscRing<Int>(capacity: 8, initial: 0))
        var out: [Int] = []
        let finished = queue.alone(
            change: { ring in
                XCTAssertTrue(ring.push { $0.pointee = 10 })
                XCTAssertTrue(ring.push { $0.pointee = 20 })
            },
            most: Self.noLimit,
            takeOut: { out.append($0.pointee) }
        )
        XCTAssertTrue(finished)
        XCTAssertEqual(out, [10, 20])
    }

    func testAloneReturnsFalseWhenTrailingDrainStopsAtMostLimit() {
        let queue = TurnQueue(ring: MpscRing<Int>(capacity: 8, initial: 0))
        var out: [Int] = []
        let finished = queue.alone(
            change: { ring in
                for value in 1 ... 4 {
                    XCTAssertTrue(ring.push { $0.pointee = value })
                }
            },
            most: 2,
            takeOut: { out.append($0.pointee) }
        )
        XCTAssertFalse(finished)
        XCTAssertEqual(out, [1, 2])
        XCTAssertTrue(queue.takeTurn(most: Self.noLimit) { out.append($0.pointee) })
        XCTAssertEqual(out, [1, 2, 3, 4])
    }

    /// W1 & Apple Silicon locality: cells, enqueuePos, dequeuePos, and taken
    /// must occupy strictly disjoint 128-byte cache lines, and a hot v4 input
    /// report + metadata must sit inside the first 64 bytes of its cell.
    func testCacheLineAlignmentAndSeparationEliminateFalseSharing() {
        let ring = DatagramRing(capacity: SatelliteSender.defaultCapacity)
        let queue = TurnQueue(ring: ring)

        XCTAssertEqual(ring.ringCapacity, 256)
        XCTAssertEqual(DatagramSlot.cellStride, 1536)
        XCTAssertEqual(DatagramSlot.cellStride % turnQueueCacheLineBytes, 0)
        XCTAssertEqual(ring.cellsBaseAddress % UInt(turnQueueCacheLineBytes), 0)
        XCTAssertEqual(ring.enqueueWordAddress % UInt(turnQueueCacheLineBytes), 0)
        XCTAssertEqual(ring.dequeueWordAddress % UInt(turnQueueCacheLineBytes), 0)
        XCTAssertEqual(queue.takenWordAddress % UInt(turnQueueCacheLineBytes), 0)

        let addresses = [
            ring.cellsBaseAddress,
            ring.enqueueWordAddress,
            ring.dequeueWordAddress,
            queue.takenWordAddress
        ]
        for first in 0 ..< addresses.count {
            for second in (first + 1) ..< addresses.count {
                let delta = addresses[first] >= addresses[second]
                    ? addresses[first] - addresses[second]
                    : addresses[second] - addresses[first]
                XCTAssertGreaterThanOrEqual(
                    delta,
                    UInt(turnQueueCacheLineBytes),
                    "control words and cell storage must stay at least 128 bytes apart"
                )
            }
        }

        let v4InputTotalBytes = DatagramSlot.datagramOffset
            + ProtocolConstants.headerSize
            + ProtocolConstants.innerHeaderSize
            + ProtocolConstants.inputPayloadBytesV4
            + ProtocolConstants.authTagSize
        XCTAssertLessThanOrEqual(v4InputTotalBytes, 64, "hot v4 input cell must fit in one 64-byte line")
    }

    func testNothingIsLeftLyingUnderTwoThreadContention() {
        let harness = TwoThreadTurnHarness()
        harness.run(rounds: 4000)
        XCTAssertEqual(harness.roundsWithStrandedItem, 0, "no item may ever remain stranded after both threads return")
        XCTAssertTrue(harness.perProducerOrderPreserved, "each producer's items must leave in strict FIFO order")
    }

    func testTakeTurnCallsFinishOncePerTurnStrictlyUnderTakenAndSkipsWhenEmpty() {
        let queue = TurnQueue(ring: MpscRing<Int>(capacity: 8, initial: 0))
        var finishes = 0
        // Empty ring: finish must NOT run.
        XCTAssertTrue(queue.takeTurn(most: 4, takeOut: { _ in 1 }, finish: { finishes += 1 }))
        XCTAssertEqual(finishes, 0)

        for value in 1 ... 3 {
            XCTAssertTrue(queue.leave { $0.pointee = value })
        }
        var consumed: [Int] = []
        var nestedTakeSkipped = false
        let done = queue.takeTurn(
            most: 8,
            takeOut: { slot in
                consumed.append(slot.pointee)
                return 1
            },
            finish: {
                finishes += 1
                // While inside `finish`, `taken` must still be held so a nested takeTurn cannot run.
                _ = queue.takeTurn(most: 8, takeOut: { _ in 1 }, finish: { finishes += 100 })
                nestedTakeSkipped = true
            }
        )
        XCTAssertTrue(done)
        XCTAssertEqual(consumed, [1, 2, 3])
        XCTAssertEqual(finishes, 1)
        XCTAssertTrue(nestedTakeSkipped)
    }

    func testTakeTurnWeightedTakeOutClampsZeroAndHandlesOvershoot() {
        let queue = TurnQueue(ring: MpscRing<Int>(capacity: 8, initial: 0))
        // Item weights: 0 (clamps to 1), 1, 2 (overshoots most=3 to 4), plus trailing item 4.
        for value in [0, 1, 2, 99] {
            XCTAssertTrue(queue.leave { $0.pointee = value })
        }
        var consumed: [Int] = []
        var finishes = 0
        let finished = queue.takeTurn(
            most: 3,
            takeOut: { slot in
                consumed.append(slot.pointee)
                return slot.pointee == 2 ? 2 : slot.pointee
            },
            finish: { finishes += 1 }
        )
        XCTAssertFalse(finished, "overshoot past most=3 with item 99 left must return false")
        XCTAssertEqual(consumed, [0, 1, 2])
        XCTAssertEqual(finishes, 1)

        let secondFinished = queue.takeTurn(
            most: 3,
            takeOut: { slot in
                consumed.append(slot.pointee)
                return 1
            },
            finish: { finishes += 1 }
        )
        XCTAssertTrue(secondFinished)
        XCTAssertEqual(consumed, [0, 1, 2, 99])
        XCTAssertEqual(finishes, 2)
    }

    func testAloneWeightedDrainInvokesFinishAndReturnsFalseOnOverflow() {
        let queue = TurnQueue(ring: MpscRing<Int>(capacity: 8, initial: 0))
        var consumed: [Int] = []
        var finishes = 0
        let finished = queue.alone(
            change: { ring in
                for value in [1, 2, 3] {
                    XCTAssertTrue(ring.push { $0.pointee = value })
                }
            },
            most: 2,
            takeOut: { slot in
                consumed.append(slot.pointee)
                return slot.pointee == 2 ? 2 : 1
            },
            finish: { finishes += 1 }
        )
        XCTAssertFalse(finished)
        XCTAssertEqual(consumed, [1, 2])
        XCTAssertEqual(finishes, 1)
    }

    func testMoonlightOutboundRingCacheLineAlignmentAndHotSlotFit() {
        let ring = MoonlightOutboundRing(capacity: MoonlightControlSession.defaultRingCapacity)
        let queue = TurnQueue(ring: ring)

        XCTAssertEqual(ring.ringCapacity, 256)
        XCTAssertEqual(MoonlightOutboundSlot.cellStride, 256)
        XCTAssertEqual(MoonlightOutboundSlot.cellStride % turnQueueCacheLineBytes, 0)
        XCTAssertEqual(ring.cellsBaseAddress % UInt(turnQueueCacheLineBytes), 0)
        XCTAssertEqual(ring.enqueueWordAddress % UInt(turnQueueCacheLineBytes), 0)
        XCTAssertEqual(ring.dequeueWordAddress % UInt(turnQueueCacheLineBytes), 0)
        XCTAssertEqual(queue.takenWordAddress % UInt(turnQueueCacheLineBytes), 0)

        let addresses = [
            ring.cellsBaseAddress,
            ring.enqueueWordAddress,
            ring.dequeueWordAddress,
            queue.takenWordAddress
        ]
        for first in 0 ..< addresses.count {
            for second in (first + 1) ..< addresses.count {
                let delta = addresses[first] >= addresses[second]
                    ? addresses[first] - addresses[second]
                    : addresses[second] - addresses[first]
                XCTAssertGreaterThanOrEqual(delta, UInt(turnQueueCacheLineBytes))
            }
        }
        let hotMultiEnd = MoonlightOutboundSlot.firstPayloadOffset + MoonlightProtocol.controllerMultiLength
        XCTAssertLessThanOrEqual(hotMultiEnd, 64, "hot CONTROLLER_MULTI cell must fit in one 64-byte line")
        XCTAssertLessThanOrEqual(
            EnetProtocol.sendReliableHeaderLength + MoonlightControlPacket.overheadLength + MoonlightOutboundSlot.maxPayloadBytes,
            144,
            "every max-size Moonlight command must fit inside EnetReliableSlab without heap fallback"
        )
    }
}

private struct LateArrivalItem {
    var value: Int
    var followedBy: (() -> Void)?
}

/// Deterministic test ring whose `consume` fires a queued late arrival between
/// observing emptiness and releasing `taken` — the exact interleaving real
/// threads race on.
private final class LateArrivalRing: TurnRing {
    let ringCapacity = 8
    private var items: [LateArrivalItem] = []
    private var pendingArrival: (() -> Void)?

    func push(_ fill: (UnsafeMutablePointer<LateArrivalItem>) -> Void) -> Bool {
        var item = LateArrivalItem(value: 0, followedBy: nil)
        fill(&item)
        items.append(item)
        return true
    }

    func consume(_ takeOut: (UnsafeMutablePointer<LateArrivalItem>) -> Void) -> Bool {
        if items.isEmpty {
            if let arrival = pendingArrival {
                pendingArrival = nil
                arrival()
            }
            return false
        }
        var front = items.removeFirst()
        takeOut(&front)
        pendingArrival = front.followedBy
        return true
    }

    func isEmpty() -> Bool {
        items.isEmpty
    }
}

private struct ProducerNumber {
    var producer = 0
    var sequence = 0
}

private final class TwoThreadTurnHarness: @unchecked Sendable {
    private let queue = TurnQueue(ring: MpscRing<ProducerNumber>(capacity: 8, initial: ProducerNumber()))
    private let roundWord = AtomicWord.allocate(0)
    private let peerDone = DispatchSemaphore(value: 0)
    private let peerGo = DispatchSemaphore(value: 0)
    private var lastOut = [0, 0]
    private(set) var perProducerOrderPreserved = true
    private(set) var roundsWithStrandedItem = 0

    deinit {
        roundWord.deallocate()
    }

    func run(rounds: Int) {
        let stop = AtomicBool(false)
        let peerExited = DispatchSemaphore(value: 0)
        Thread { [self] in
            while true {
                peerGo.wait()
                if stop.get() {
                    peerExited.signal()
                    return
                }
                let round = Int(roundWord.load())
                step(producer: 1, sequence: round)
                peerDone.signal()
            }
        }.start()

        for round in 1 ... rounds {
            roundWord.store(Int64(round))
            peerGo.signal()
            step(producer: 0, sequence: round)
            peerDone.wait()
            if !queue.ring.isEmpty() {
                roundsWithStrandedItem += 1
                _ = queue.takeTurn(most: 100) { slot in record(slot.pointee) }
            }
        }
        stop.set(true)
        peerGo.signal()
        peerExited.wait()
    }

    private func step(producer: Int, sequence: Int) {
        _ = queue.leave { slot in
            slot.pointee = ProducerNumber(producer: producer, sequence: sequence)
        }
        _ = queue.takeTurn(most: 100) { slot in
            record(slot.pointee)
        }
    }

    private func record(_ item: ProducerNumber) {
        if item.sequence <= lastOut[item.producer] {
            perProducerOrderPreserved = false
        }
        lastOut[item.producer] = item.sequence
    }
}
