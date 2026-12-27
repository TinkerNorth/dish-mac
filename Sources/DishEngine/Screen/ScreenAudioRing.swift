// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.
//
// Preallocated lock-free SPSC sample ring for protocol-6 5 ms PC sound:
// the decode queue writes variable-length 5 ms stereo windows (including the
// 120-frame priming packet) and CoreAudio's DefaultOutput render callback
// reads with zero locks and zero heap allocations.

import DishCore
import Foundation

/// Lock-free SPSC stereo float32 ring with a 10 ms playout cushion and a
/// bounded 160 ms latency ceiling.
final class ScreenAudioRing: @unchecked Sendable {

    static let windowSamples = ScreenMediaConstants.audioFrameSamples * ScreenMediaConstants.audioChannels
    /// Start playback once two 5 ms windows (10 ms) are queued.
    static let startThresholdSamples = windowSamples * 2

    private let storage: UnsafeMutablePointer<Float>
    private let capacity: Int
    private let readPos = AtomicWord.allocate(0)
    private let writePos = AtomicWord.allocate(0)
    private let discardBefore = AtomicWord.allocate(0)
    private let underrunCount = AtomicWord.allocate(0)
    private let overflowCount = AtomicWord.allocate(0)
    /// Owned solely by the CoreAudio RT consumer thread.
    private var playing = false

    init(capacityWindows: Int = 32) {
        capacity = Self.windowSamples * max(4, capacityWindows)
        storage = UnsafeMutablePointer<Float>.allocate(capacity: capacity)
        storage.initialize(repeating: 0, count: capacity)
    }

    deinit {
        storage.deallocate()
        readPos.deallocate()
        writePos.deallocate()
        discardBefore.deallocate()
        underrunCount.deallocate()
        overflowCount.deallocate()
    }

    var underruns: Int {
        Int(underrunCount.load())
    }

    var overflows: Int {
        Int(overflowCount.load())
    }

    var queuedSamples: Int {
        let read = max(readPos.load(), discardBefore.load())
        let written = writePos.load()
        return max(0, Int(written - read))
    }

    /// Producer (`dish.screen.audioDecode` queue): append `source` stereo floats.
    /// Drops incoming samples when the ring is full so latency never grows unbounded.
    /// Uses `readPos.load()` (never `discardBefore`) so a concurrent `clear()` can
    /// never let the producer overwrite samples the CoreAudio RT thread is copying.
    func write(_ source: UnsafeBufferPointer<Float>) {
        let count = source.count
        guard count > 0, let base = source.baseAddress else { return }
        let written = writePos.loadRelaxed()
        let read = readPos.load()
        let available = Int(written - read)
        guard available + count <= capacity else {
            overflowCount.fetchAddRelaxed(1)
            return
        }
        let start = Int(written % Int64(capacity))
        let first = min(count, capacity - start)
        storage.advanced(by: start).update(from: base, count: first)
        if first < count {
            storage.update(from: base.advanced(by: first), count: count - first)
        }
        writePos.store(written + Int64(count))
    }

    /// Producer convenience overload for tests.
    func write(_ samples: [Float]) {
        samples.withUnsafeBufferPointer(write)
    }

    /// Consumer (CoreAudio DefaultOutput RT thread): fill `count` stereo floats,
    /// outputting silence while cushioning or on underrun. Zero locks, zero allocations.
    func read(into buffer: UnsafeMutablePointer<Float>, count: Int) {
        guard count > 0 else { return }
        var read = readPos.loadRelaxed()
        let discard = discardBefore.load()
        if read < discard {
            read = discard
            readPos.store(read)
            playing = false
        }
        let written = writePos.load()
        let available = Int(written - read)
        if !playing {
            guard available >= Self.startThresholdSamples, available >= count else {
                buffer.update(repeating: 0, count: count)
                return
            }
            playing = true
        }
        guard available >= count else {
            // Drain any remaining partial tail cleanly or silence on empty.
            if available > 0 {
                copyOut(from: read, count: available, into: buffer)
                buffer.advanced(by: available).update(repeating: 0, count: count - available)
                readPos.store(read + Int64(available))
            } else {
                buffer.update(repeating: 0, count: count)
            }
            playing = false
            underrunCount.fetchAddRelaxed(1)
            return
        }
        copyOut(from: read, count: count, into: buffer)
        readPos.store(read + Int64(count))
    }

    /// Wait-free discard safe while the audio unit is running.
    func clear() {
        let target = writePos.load()
        while true {
            let current = discardBefore.load()
            if current >= target {
                break
            }
            if discardBefore.compareExchange(expected: current, desired: target) {
                break
            }
        }
    }

    /// Reset positions after the audio unit has stopped.
    func resetWhileStopped() {
        readPos.store(0)
        writePos.store(0)
        discardBefore.store(0)
        playing = false
    }

    private func copyOut(from start: Int64, count: Int, into buffer: UnsafeMutablePointer<Float>) {
        let offset = Int(start % Int64(capacity))
        let first = min(count, capacity - offset)
        buffer.update(from: storage.advanced(by: offset), count: first)
        if first < count {
            buffer.advanced(by: first).update(from: storage, count: count - first)
        }
    }
}
