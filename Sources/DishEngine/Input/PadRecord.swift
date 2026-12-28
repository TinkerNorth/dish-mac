// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import Foundation

/// What a pad last sent, as the main actor reads it.
struct LatestInput: Equatable {
    var raw: GamepadReport?
    var filtered: GamepadReport?
    var motion: MotionSample?
    var touch: TouchpadSample?
    var scrollV: Int16 = 0
    var reports: UInt64 = 0
}

/// A pad's last report, motion sample and touch, written only by the
/// publishing thread and read by the main actor under a seqlock: the writer
/// makes the sequence odd, stores, and makes it even again; a reader keeps a
/// copy only when the sequence was even and unchanged across its loads. The
/// counts are words of their own.
final class PadRecord {
    private enum Slot: Int, CaseIterable {
        case sequence, rawLow, rawHigh, filteredLow, filteredHigh, motionLow, motionHigh, touchLow, touchHigh, scrollV, present
        case reports, motion
    }

    private static let hasReport: Int64 = 1
    private static let hasMotion: Int64 = 2
    private static let hasTouch: Int64 = 4
    private static let readAttempts = 64

    private let words = UnsafeMutablePointer<Int64>.allocate(capacity: Slot.allCases.count)

    init() {
        words.initialize(repeating: 0, count: Slot.allCases.count)
    }

    deinit {
        words.deallocate()
    }

    private func word(_ slot: Slot) -> AtomicWord {
        AtomicWord(address: words + slot.rawValue)
    }

    var reportCount: UInt64 {
        UInt64(bitPattern: word(.reports).loadRelaxed())
    }

    var motionCount: UInt64 {
        UInt64(bitPattern: word(.motion).loadRelaxed())
    }

    func write(raw: GamepadReport, filtered: GamepadReport) {
        writing {
            word(.rawLow).storeRelaxed(raw.packedLow)
            word(.rawHigh).storeRelaxed(raw.packedHigh)
            word(.filteredLow).storeRelaxed(filtered.packedLow)
            word(.filteredHigh).storeRelaxed(filtered.packedHigh)
            word(.present).storeRelaxed(word(.present).loadRelaxed() | Self.hasReport)
        }
        word(.reports).storeRelaxed(word(.reports).loadRelaxed() &+ 1)
    }

    func write(motion: MotionSample) {
        writing {
            word(.motionLow).storeRelaxed(motion.packedLow)
            word(.motionHigh).storeRelaxed(motion.packedHigh)
            word(.present).storeRelaxed(word(.present).loadRelaxed() | Self.hasMotion)
        }
        word(.motion).storeRelaxed(word(.motion).loadRelaxed() &+ 1)
    }

    func write(touch: TouchpadSample, scrollV: Int16) {
        writing {
            word(.touchLow).storeRelaxed(touch.packedLow)
            word(.touchHigh).storeRelaxed(touch.packedHigh)
            word(.scrollV).storeRelaxed(Int64(scrollV))
            word(.present).storeRelaxed(word(.present).loadRelaxed() | Self.hasTouch)
        }
    }

    /// The writer's bracket: odd, the stores, even.
    private func writing(_ stores: () -> Void) {
        let sequence = word(.sequence).loadRelaxed()
        word(.sequence).storeRelaxed(sequence &+ 1)
        atomicFenceRelease()
        stores()
        word(.sequence).store(sequence &+ 2)
    }

    /// A consistent copy, or nil when a writer kept the record busy through
    /// every attempt.
    func read() -> LatestInput? {
        for _ in 0 ..< Self.readAttempts {
            let before = word(.sequence).load()
            if before & 1 == 0 {
                let copy = loadFields()
                atomicFenceAcquire()
                if word(.sequence).loadRelaxed() == before {
                    return copy
                }
            }
            sched_yield()
        }
        return nil
    }

    private func loadFields() -> LatestInput {
        let present = word(.present).loadRelaxed()
        var input = LatestInput(reports: reportCount)
        if present & Self.hasReport != 0 {
            input.raw = GamepadReport(packedLow: word(.rawLow).loadRelaxed(), high: word(.rawHigh).loadRelaxed())
            input.filtered = GamepadReport(packedLow: word(.filteredLow).loadRelaxed(), high: word(.filteredHigh).loadRelaxed())
        }
        if present & Self.hasMotion != 0 {
            input.motion = MotionSample(packedLow: word(.motionLow).loadRelaxed(), high: word(.motionHigh).loadRelaxed())
        }
        if present & Self.hasTouch != 0 {
            input.touch = TouchpadSample(packedLow: word(.touchLow).loadRelaxed(), high: word(.touchHigh).loadRelaxed())
            input.scrollV = Int16(truncatingIfNeeded: word(.scrollV).loadRelaxed())
        }
        return input
    }
}

// MARK: - The record's packing: each value as two words, bit for bit

private func field(_ value: Int16, at shift: Int64) -> Int64 {
    Int64(UInt16(bitPattern: value)) << shift
}

private func int16(_ word: Int64, at shift: Int64) -> Int16 {
    Int16(bitPattern: UInt16(truncatingIfNeeded: word >> shift))
}

extension GamepadReport {
    var packedLow: Int64 {
        Int64(buttons) | Int64(lt) << 16 | Int64(rt) << 24 | field(lx, at: 32) | field(ly, at: 48)
    }

    var packedHigh: Int64 {
        field(rx, at: 0) | field(ry, at: 16) | Int64(extButtons) << 32
    }

    init(packedLow low: Int64, high: Int64) {
        self.init(
            buttons: UInt16(truncatingIfNeeded: low),
            lt: UInt8(truncatingIfNeeded: low >> 16),
            rt: UInt8(truncatingIfNeeded: low >> 24),
            lx: int16(low, at: 32),
            ly: int16(low, at: 48),
            rx: int16(high, at: 0),
            ry: int16(high, at: 16),
            extButtons: UInt32(truncatingIfNeeded: high >> 32)
        )
    }
}

extension MotionSample {
    var packedLow: Int64 {
        field(gyroX, at: 0) | field(gyroY, at: 16) | field(gyroZ, at: 32) | field(accelX, at: 48)
    }

    var packedHigh: Int64 {
        field(accelY, at: 0) | field(accelZ, at: 16)
    }

    init(packedLow low: Int64, high: Int64) {
        self.init(
            gyroX: int16(low, at: 0),
            gyroY: int16(low, at: 16),
            gyroZ: int16(low, at: 32),
            accelX: int16(low, at: 48),
            accelY: int16(high, at: 0),
            accelZ: int16(high, at: 16)
        )
    }
}

extension TouchpadSample {
    var packedLow: Int64 {
        field(finger0.x, at: 0) | field(finger0.y, at: 16) | field(finger1.x, at: 32) | field(finger1.y, at: 48)
    }

    var packedHigh: Int64 {
        (finger0.active ? 1 : 0) | Int64(finger0.id) << 1 | (finger1.active ? 1 << 9 : 0) | Int64(finger1.id) << 10
            | (buttonPressed ? 1 << 18 : 0) | (rightButtonPressed ? 1 << 19 : 0)
    }

    init(packedLow low: Int64, high: Int64) {
        self.init(
            finger0: TouchpadFinger(
                active: high & 1 != 0,
                id: UInt8(truncatingIfNeeded: high >> 1),
                x: int16(low, at: 0),
                y: int16(low, at: 16)
            ),
            finger1: TouchpadFinger(
                active: high & 1 << 9 != 0,
                id: UInt8(truncatingIfNeeded: high >> 10),
                x: int16(low, at: 32),
                y: int16(low, at: 48)
            ),
            buttonPressed: high & 1 << 18 != 0,
            rightButtonPressed: high & 1 << 19 != 0
        )
    }
}

extension GamepadInputProcessor.Deadzones {
    var packed: Int64 {
        field(stickFlat, at: 0) | Int64(triggerFlat) << 16
    }

    init(packed word: Int64) {
        self.init(stickFlat: int16(word, at: 0), triggerFlat: UInt8(truncatingIfNeeded: word >> 16))
    }
}
