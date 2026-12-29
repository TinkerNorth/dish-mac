// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.
//
// Preallocated lock-free SPSC sample ring backed by POD C `DishAudioRing`
// (128-byte cache-line padded) supporting 2.0 / 5.1 / 7.1 48 kHz Float32 PCM
// and adaptive PI fractional clock-drift resampling (`0.995..1.005`).
// CoreAudio's RT render callback pulls directly through the raw C pointer with
// ZERO Swift ARC, ZERO escaping closures, and ZERO `swift_beginAccess`.

import DishAtomics
import DishCore
import Foundation

/// Lock-free SPSC multichannel Float32 ring backed by POD C `DishAudioRing`.
final class ScreenAudioRing: @unchecked Sendable {

    static let windowSamples = ScreenMediaConstants.audioFrameSamples * ScreenMediaConstants.audioChannels
    /// Start playback once two 5 ms windows (10 ms) are queued.
    static let startThresholdSamples = windowSamples * 2

    let channels: Int
    private let storage: OpaquePointer?

    init(capacityWindows: Int = 32, channels: Int = ScreenMediaConstants.audioChannels) {
        let clampedChannels = (channels == 6 || channels == 8) ? channels : ScreenMediaConstants.audioChannels
        self.channels = clampedChannels
        let capacityFrames = UInt32(ScreenMediaConstants.audioFrameSamples * max(4, capacityWindows))
        storage = dish_audio_ring_create(capacityFrames, UInt32(clampedChannels))
    }

    deinit {
        if let storage {
            dish_audio_ring_destroy(storage)
        }
    }

    /// Raw POD C `DishAudioRing*` passed directly to CoreAudio `AURenderCallback`
    /// (`inputProcRefCon`) so the RT audio thread never touches a Swift object.
    var rawRingPointer: UnsafeMutableRawPointer? {
        storage.map(UnsafeMutableRawPointer.init)
    }

    var underruns: Int {
        storage.map { Int(dish_audio_ring_underruns($0)) } ?? 0
    }

    var overflows: Int {
        storage.map { Int(dish_audio_ring_overflows($0)) } ?? 0
    }

    var queuedSamples: Int {
        guard let storage else { return 0 }
        return Int(dish_audio_ring_queued_frames(storage)) * channels
    }

    var currentResampleRate: Double {
        storage.map { dish_audio_ring_current_rate($0) } ?? 1.0
    }

    func setResamplingEnabled(_ enabled: Bool) {
        if let storage {
            dish_audio_ring_set_resampling_enabled(storage, enabled)
        }
    }

    var isLocalMuted: Bool {
        storage.map { dish_audio_ring_is_local_muted($0) } ?? false
    }

    func setLocalMuted(_ muted: Bool) {
        if let storage {
            dish_audio_ring_set_local_muted(storage, muted)
        }
    }

    /// Producer (`dish.screen.audioDecode` queue): append interleaved floats.
    func write(_ source: UnsafeBufferPointer<Float>) {
        guard let storage, let base = source.baseAddress, channels > 0 else { return }
        let frames = source.count / channels
        guard frames > 0 else { return }
        _ = dish_audio_ring_write(storage, base, UInt32(frames))
    }

    /// Producer convenience overload for tests.
    func write(_ samples: [Float]) {
        samples.withUnsafeBufferPointer(write)
    }

    /// Consumer: fill `count` interleaved floats using PI fractional drift resampling.
    func read(into buffer: UnsafeMutablePointer<Float>, count: Int) {
        guard count > 0, channels > 0 else { return }
        guard let storage else {
            buffer.update(repeating: 0, count: count)
            return
        }
        let frames = count / channels
        guard frames > 0 else { return }
        dish_audio_ring_read_resampled(storage, buffer, UInt32(frames))
    }

    /// Wait-free discard safe while CoreAudio's RT audio unit is running.
    func clear() {
        if let storage {
            dish_audio_ring_clear(storage)
        }
    }

    /// Reset indices and PI servo after the audio unit has stopped.
    func resetWhileStopped() {
        if let storage {
            dish_audio_ring_reset_stopped(storage)
        }
    }
}
