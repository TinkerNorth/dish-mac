// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.
//
// The reports "Help support this controller" records, crossing from the
// capture's thread to the main actor. Lock-free overwrite-oldest SPSC ring with
// per-slot seqlocks (zero locks, zero allocations on the capture thread) plus
// the first twenty reports at rest of `usb-descriptors-v1`.

import DishCore
import Foundation

final class HidReportRing: @unchecked Sendable {
    static let slotCount = 64
    private static let slotMask = slotCount - 1
    /// A report longer than this is kept to its first bytes.
    static let slotBytes = 128
    static let restCount = SupportLimits.restReports

    private let storage: UnsafeMutablePointer<UInt8>
    private let lengths: UnsafeMutablePointer<Int>
    private let slotSeqs: UnsafeMutablePointer<Int64>
    private let restStorage: UnsafeMutablePointer<UInt8>
    private let restLengths: UnsafeMutablePointer<Int>
    private let restTimes: UnsafeMutablePointer<UInt64>
    private let restSeqs: UnsafeMutablePointer<Int64>
    private let lastReport: UnsafeMutablePointer<UInt8>

    private let writePos = AtomicWord.allocate(0)
    private let readPos = AtomicWord.allocate(0)
    private let restPublished = AtomicWord.allocate(0)
    private let restartGen = AtomicWord.allocate(0)

    // Owned exclusively by the single producer (capture thread).
    private var seenRestartGen: Int64 = 0
    private var producerWritePos: Int64 = 0
    private var producerRestCount = 0
    private var lastLength = -1

    init() {
        storage = UnsafeMutablePointer<UInt8>.allocate(capacity: Self.slotCount * Self.slotBytes)
        storage.initialize(repeating: 0, count: Self.slotCount * Self.slotBytes)
        lengths = UnsafeMutablePointer<Int>.allocate(capacity: Self.slotCount)
        lengths.initialize(repeating: 0, count: Self.slotCount)
        slotSeqs = UnsafeMutablePointer<Int64>.allocate(capacity: Self.slotCount)
        slotSeqs.initialize(repeating: 0, count: Self.slotCount)
        restStorage = UnsafeMutablePointer<UInt8>.allocate(capacity: Self.restCount * Self.slotBytes)
        restStorage.initialize(repeating: 0, count: Self.restCount * Self.slotBytes)
        restLengths = UnsafeMutablePointer<Int>.allocate(capacity: Self.restCount)
        restLengths.initialize(repeating: 0, count: Self.restCount)
        restTimes = UnsafeMutablePointer<UInt64>.allocate(capacity: Self.restCount)
        restTimes.initialize(repeating: 0, count: Self.restCount)
        restSeqs = UnsafeMutablePointer<Int64>.allocate(capacity: Self.restCount)
        restSeqs.initialize(repeating: 0, count: Self.restCount)
        lastReport = UnsafeMutablePointer<UInt8>.allocate(capacity: Self.slotBytes)
        lastReport.initialize(repeating: 0, count: Self.slotBytes)
    }

    deinit {
        storage.deallocate()
        lengths.deallocate()
        slotSeqs.deallocate()
        restStorage.deallocate()
        restLengths.deallocate()
        restTimes.deallocate()
        restSeqs.deallocate()
        lastReport.deallocate()
        writePos.deallocate()
        readPos.deallocate()
        restPublished.deallocate()
        restartGen.deallocate()
    }

    /// A new capture: nothing held, and no report is the last one yet.
    func restart() {
        _ = restartGen.fetchAdd(1)
        restPublished.store(0)
        readPos.store(writePos.load())
    }

    /// On the main actor: the capture's first reports, oldest first, each
    /// with the uptime it arrived at.
    func restReports() -> [TimedReport] {
        let gen = restartGen.load()
        let count = min(Int(restPublished.load()), Self.restCount)
        var reports: [TimedReport] = []
        reports.reserveCapacity(count)
        for index in 0 ..< count {
            let seqWord = AtomicWord(address: restSeqs.advanced(by: index))
            let s1 = seqWord.load()
            guard (s1 & 1) == 0, s1 != 0 else { continue }
            let length = min(max(0, restLengths[index]), Self.slotBytes)
            let uptime = restTimes[index]
            let bytes = Array(UnsafeBufferPointer(start: restStorage + index * Self.slotBytes, count: length))
            atomicFenceAcquire()
            let s2 = seqWord.load()
            guard s2 == s1, restartGen.load() == gen else { continue }
            reports.append(TimedReport(bytes: bytes, uptimeNs: uptime))
        }
        return reports
    }

    /// On the capture's thread: lock-free, zero heap allocations.
    func write(_ report: UnsafeBufferPointer<UInt8>, uptimeNs: UInt64 = DispatchTime.now().uptimeNanoseconds) {
        let currentGen = restartGen.load()
        if currentGen != seenRestartGen {
            seenRestartGen = currentGen
            producerRestCount = 0
            lastLength = -1
        }
        let length = min(report.count, Self.slotBytes)
        holdAtRest(report, length: length, uptimeNs: uptimeNs)
        guard !repeatsLast(report, length: length) else { return }

        let pos = producerWritePos
        let idx = Int(pos) & Self.slotMask
        let seqWord = AtomicWord(address: slotSeqs.advanced(by: idx))
        let writingSeq = (pos &* 2) &+ 1
        seqWord.store(writingSeq)
        atomicFenceRelease()

        let slot = storage + idx * Self.slotBytes
        if let base = report.baseAddress, length > 0 {
            slot.update(from: base, count: length)
            lastReport.update(from: base, count: length)
        }
        lengths[idx] = length
        lastLength = length

        seqWord.store(writingSeq &+ 1)
        producerWritePos = pos &+ 1
        writePos.store(producerWritePos)
    }

    /// On the main actor: the reports held, oldest first, and the ring emptied.
    func drain() -> [[UInt8]] {
        let end = writePos.load()
        let currentRead = readPos.loadRelaxed()
        guard end > currentRead else { return [] }
        let start = max(currentRead, end &- Int64(Self.slotCount))
        var reports: [[UInt8]] = []
        reports.reserveCapacity(Int(end &- start))
        var pos = start
        while pos < end {
            let idx = Int(pos) & Self.slotMask
            let seqWord = AtomicWord(address: slotSeqs.advanced(by: idx))
            let expectedSeq = (pos &* 2) &+ 2
            let s1 = seqWord.load()
            if s1 == expectedSeq {
                let length = min(max(0, lengths[idx]), Self.slotBytes)
                let bytes = Array(UnsafeBufferPointer(start: storage + idx * Self.slotBytes, count: length))
                atomicFenceAcquire()
                if seqWord.load() == s1 {
                    reports.append(bytes)
                }
            }
            pos &+= 1
        }
        readPos.store(end)
        return reports
    }

    /// Until twenty are held, every report is kept.
    private func holdAtRest(_ report: UnsafeBufferPointer<UInt8>, length: Int, uptimeNs: UInt64) {
        guard producerRestCount < Self.restCount else { return }
        let idx = producerRestCount
        let seqWord = AtomicWord(address: restSeqs.advanced(by: idx))
        let odd = seqWord.loadRelaxed() &+ 1
        seqWord.store(odd)
        atomicFenceRelease()

        let slot = restStorage + idx * Self.slotBytes
        if let base = report.baseAddress, length > 0 {
            slot.update(from: base, count: length)
        }
        restLengths[idx] = length
        restTimes[idx] = uptimeNs

        seqWord.store(odd &+ 1)
        producerRestCount += 1
        restPublished.store(Int64(producerRestCount))
    }

    private func repeatsLast(_ report: UnsafeBufferPointer<UInt8>, length: Int) -> Bool {
        guard lastLength == length else { return false }
        var index = 0
        while index < length {
            if lastReport[index] != report[index] {
                return false
            }
            index += 1
        }
        return true
    }
}
