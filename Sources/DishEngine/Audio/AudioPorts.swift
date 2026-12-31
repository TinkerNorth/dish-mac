// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import CoreAudio
import DishCore
import Foundation

/// The IO edges the engine opens, behind a seam so a test can play the
/// device's IO thread itself.
protocol AudioOutputPort: AnyObject {
    func start() -> Bool
    func stop()
}

protocol AudioInputPort: AnyObject {
    func start() -> Bool
    func stop()
}

protocol AudioPortFactory {
    func makeOutput(device: AudioObjectID, channels: Int, render: @escaping AudioRender) -> AudioOutputPort?
    func makeInput(device: AudioObjectID, channels: Int, capture: @escaping AudioCapture) -> AudioInputPort?
}

extension PadAudioOutput: AudioOutputPort {}
extension PadAudioInput: AudioInputPort {}

/// Opens nothing: the composition root's default outside the app.
struct InertAudioPorts: AudioPortFactory {
    func makeOutput(device _: AudioObjectID, channels _: Int, render _: @escaping AudioRender) -> AudioOutputPort? {
        nil
    }

    func makeInput(device _: AudioObjectID, channels _: Int, capture _: @escaping AudioCapture) -> AudioInputPort? {
        nil
    }
}

/// The real edges: the HAL output unit bound to the pad's device.
struct CoreAudioPorts: AudioPortFactory {
    func makeOutput(device: AudioObjectID, channels: Int, render: @escaping AudioRender) -> AudioOutputPort? {
        PadAudioOutput(device: device, channels: channels, render: render)
    }

    func makeInput(device: AudioObjectID, channels: Int, capture: @escaping AudioCapture) -> AudioInputPort? {
        PadAudioInput(device: device, channels: channels, render: capture)
    }
}

/// A preallocated, lock-free single-producer, single-consumer ring of
/// interleaved samples, in whole 20 ms windows. The decode queue writes, the
/// device's IO thread reads with zero locks and zero heap allocations. It
/// carries the fleet's cushion: play starts once two windows are queued, and
/// an underrun waits for two again.
final class WindowRing: @unchecked Sendable {
    static let startThresholdFrames = 2

    private let storage: UnsafeMutablePointer<Float>
    private let capacity: Int
    private let readPos = AtomicWord.allocatePadded(0)
    private let writePos = AtomicWord.allocatePadded(0)
    private let discardBefore = AtomicWord.allocatePadded(0)
    private let underrunCount = AtomicWord.allocatePadded(0)
    /// Owned solely by the consumer (Core Audio IO thread) while running;
    /// stored as a padded atomic word to avoid Swift `swift_beginAccess` on RT.
    private let playingWord = AtomicWord.allocatePadded(0)
    private let windowSamples: Int
    private let channels: Int
    let capacityWindows: Int

    init(channels: Int, capacityWindows: Int = 16) {
        self.channels = channels
        windowSamples = AudioWire.samplesPerChannel * channels
        self.capacityWindows = capacityWindows
        capacity = windowSamples * capacityWindows
        storage = UnsafeMutablePointer<Float>.allocate(capacity: capacity)
        storage.initialize(repeating: 0, count: capacity)
    }

    deinit {
        storage.deallocate()
        readPos.deallocatePadded()
        writePos.deallocatePadded()
        discardBefore.deallocatePadded()
        underrunCount.deallocatePadded()
        playingWord.deallocatePadded()
    }

    var underruns: Int {
        Int(underrunCount.load())
    }

    /// Producer (decode queue): one window in; drops incoming window when full
    /// so the producer never mutates `readPos` underneath the IO thread.
    func write(_ window: [Float]) {
        window.withUnsafeBufferPointer(write)
    }

    /// Zero-allocation producer entry point taking a raw PCM slice directly
    /// from `OpusDecoder`'s reusable scratch buffer.
    func write(_ source: UnsafeBufferPointer<Float>) {
        guard source.count == windowSamples, let base = source.baseAddress else { return }
        let written = writePos.loadRelaxed()
        let read = readPos.load()
        let available = Int(written - read)
        guard available + windowSamples <= capacity else { return }
        let start = Int(written % Int64(capacity))
        let first = min(windowSamples, capacity - start)
        storage.advanced(by: start).update(from: base, count: first)
        if first < windowSamples {
            storage.update(from: base.advanced(by: first), count: windowSamples - first)
        }
        writePos.store(written + Int64(windowSamples))
    }

    /// Consumer (IO thread): `count` samples out, silence while cushioning or empty.
    func read(into buffer: UnsafeMutablePointer<Float>, count: Int) {
        guard let start = prepareRead(samples: count) else {
            buffer.update(repeating: 0, count: count)
            return
        }
        let offset = Int(start % Int64(capacity))
        let first = min(count, capacity - offset)
        buffer.update(from: storage.advanced(by: offset), count: first)
        if first < count {
            buffer.advanced(by: first).update(from: storage, count: count - first)
        }
        readPos.store(start + Int64(count))
    }

    /// Consumer (IO thread): reads `frames` stereo frames directly into a
    /// destination buffer of `destChannels` starting at `channelOffset`. Zero
    /// locks and zero heap allocations; leaves destination untouched on silence.
    func readInterleaved(into buffer: UnsafeMutablePointer<Float>, frames: Int, destChannels: Int, channelOffset: Int) {
        let count = frames * channels
        guard count > 0, let start = prepareRead(samples: count) else { return }
        var ringIndex = Int(start % Int64(capacity))
        var frame = 0
        while frame < frames {
            let dest = frame * destChannels + channelOffset
            var channel = 0
            while channel < channels {
                buffer[dest + channel] = storage[ringIndex]
                ringIndex += 1
                if ringIndex == capacity {
                    ringIndex = 0
                }
                channel += 1
            }
            frame += 1
        }
        readPos.store(start + Int64(count))
    }

    private func prepareRead(samples count: Int) -> Int64? {
        var read = readPos.loadRelaxed()
        let discard = discardBefore.load()
        if read < discard {
            read = discard
            readPos.store(read)
            playingWord.storeRelaxed(0)
        }
        let written = writePos.load()
        let available = Int(written - read)
        if playingWord.loadRelaxed() == 0 {
            guard available >= Self.startThresholdFrames * windowSamples else { return nil }
            playingWord.storeRelaxed(1)
        }
        guard available >= count else {
            playingWord.storeRelaxed(0)
            underrunCount.fetchAddRelaxed(1)
            return nil
        }
        return read
    }

    var queuedWindows: Int {
        let read = max(readPos.load(), discardBefore.load())
        let written = writePos.load()
        return max(0, Int(written - read)) / windowSamples
    }

    /// Wait-free discard safe while the IO thread is running.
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

    /// Full reset called on the producer queue only while the output is stopped.
    func resetWhileStopped() {
        readPos.store(0)
        writePos.store(0)
        discardBefore.store(0)
        playingWord.storeRelaxed(0)
    }
}

/// Preallocated lock-free SPSC sample ring for Core Audio microphone capture.
/// The Core Audio RT input thread pushes with zero locks and zero allocations;
/// the capture queue pops whole 20 ms windows.
final class MicSampleRing: @unchecked Sendable {
    private let storage: UnsafeMutablePointer<Float>
    private let capacity: Int
    private let windowSamples: Int
    private let readPos = AtomicWord.allocate(0)
    private let writePos = AtomicWord.allocate(0)

    init(windowSamples: Int = AudioWire.samplesPerChannel, capacityWindows: Int = 16) {
        self.windowSamples = windowSamples
        capacity = windowSamples * capacityWindows
        storage = UnsafeMutablePointer<Float>.allocate(capacity: capacity)
        storage.initialize(repeating: 0, count: capacity)
    }

    deinit {
        storage.deallocate()
        readPos.deallocate()
        writePos.deallocate()
    }

    /// Producer (Core Audio RT input thread): copies up to `frames` mono
    /// samples without locking or allocating. Returns total queued samples.
    @discardableResult
    func push(_ samples: UnsafePointer<Float>, frames: Int) -> Int {
        guard frames > 0 else { return 0 }
        let written = writePos.loadRelaxed()
        let read = readPos.load()
        let available = Int(written - read)
        let take = min(frames, capacity - available)
        guard take > 0 else { return available }
        let start = Int(written % Int64(capacity))
        let first = min(take, capacity - start)
        storage.advanced(by: start).update(from: samples, count: first)
        if first < take {
            storage.update(from: samples.advanced(by: first), count: take - first)
        }
        writePos.store(written + Int64(take))
        return available + take
    }

    /// Consumer (capture queue): copies one full window into `destination` if
    /// available, advancing `readPos` with release semantics.
    func popWindow(into destination: inout [Float]) -> Bool {
        guard destination.count == windowSamples else { return false }
        let read = readPos.loadRelaxed()
        let written = writePos.load()
        guard Int(written - read) >= windowSamples else { return false }
        let start = Int(read % Int64(capacity))
        let first = min(windowSamples, capacity - start)
        destination.withUnsafeMutableBufferPointer { target in
            guard let base = target.baseAddress else { return }
            base.update(from: storage.advanced(by: start), count: first)
            if first < windowSamples {
                base.advanced(by: first).update(from: storage, count: windowSamples - first)
            }
        }
        readPos.store(read + Int64(windowSamples))
        return true
    }
}
