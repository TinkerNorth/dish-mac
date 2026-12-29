// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.
//
// Pure, zero-allocation CoreAudio surround channel layout math shared across
// Opus multistream decode, RFC 7845 Vorbis PCM16 remapping, and ITU-R BS.775
// fold-down (`ERR-WIRE-02`, `ERR-WIRE-03`, `APP-EDGE-08`, `APP-EDGE-11`, `APP-EDGE-12`).

import Foundation

/// Single entry describing how one Opus multistream elementary decoder maps into
/// interleaved CoreAudio output channels (`MPEG_5_1_A` / `MPEG_7_1_C`).
public struct OpusMultistreamScatterEntry: Equatable, Hashable, Sendable {
    public let streamChannels: Int
    public let leftOutputIndex: Int
    public let rightOutputIndex: Int

    public init(streamChannels: Int, leftOutputIndex: Int, rightOutputIndex: Int) {
        self.streamChannels = streamChannels
        self.leftOutputIndex = leftOutputIndex
        self.rightOutputIndex = rightOutputIndex
    }
}

/// Pure, lock-free, allocation-free surround channel math.
///
/// Canonical CoreAudio layouts:
/// - `MPEG_5_1_A` (6 ch): `[0: FL, 1: FR, 2: FC, 3: LFE, 4: RL, 5: RR]`
/// - `MPEG_7_1_C` (8 ch): `[0: FL, 1: FR, 2: FC, 3: LFE, 4: SL, 5: SR, 6: RL, 7: RR]`
///
/// RFC 7845 Vorbis order (used unconditionally on the wire for Opus family 1 and `AUDIO_FLAG_PCM16`):
/// - 5.1 (6 ch): `[0: FL, 1: FC, 2: FR, 3: RL, 4: RR, 5: LFE]`
/// - 7.1 (8 ch): `[0: FL, 1: FC, 2: FR, 3: SL, 4: SR, 5: RL, 6: RR, 7: LFE]`
public enum AudioChannelLayoutMath {

    /// ITU-R BS.775 -3.01 dB coefficient (`1 / sqrt(2)`).
    public static let bs775Coefficient: Float = 0.70710678

    /// Opus multistream family-1 scatter map targeting CoreAudio `MPEG_5_1_A`.
    /// Streams: 0=(FL,FR), 1=(RL,RR), 2=(FC), 3=(LFE).
    public static let opus51ScatterMap: [OpusMultistreamScatterEntry] = [
        OpusMultistreamScatterEntry(streamChannels: 2, leftOutputIndex: 0, rightOutputIndex: 1),
        OpusMultistreamScatterEntry(streamChannels: 2, leftOutputIndex: 4, rightOutputIndex: 5),
        OpusMultistreamScatterEntry(streamChannels: 1, leftOutputIndex: 2, rightOutputIndex: -1),
        OpusMultistreamScatterEntry(streamChannels: 1, leftOutputIndex: 3, rightOutputIndex: -1)
    ]

    /// Opus multistream family-1 scatter map targeting CoreAudio `MPEG_7_1_C`
    /// (`[FL, FR, FC, LFE, SL, SR, RL, RR]` — Side BEFORE Rear!).
    /// Streams: 0=(FL,FR), 1=(SL,SR), 2=(RL,RR), 3=(FC), 4=(LFE).
    public static let opus71ScatterMap: [OpusMultistreamScatterEntry] = [
        OpusMultistreamScatterEntry(streamChannels: 2, leftOutputIndex: 0, rightOutputIndex: 1),
        OpusMultistreamScatterEntry(streamChannels: 2, leftOutputIndex: 4, rightOutputIndex: 5),
        OpusMultistreamScatterEntry(streamChannels: 2, leftOutputIndex: 6, rightOutputIndex: 7),
        OpusMultistreamScatterEntry(streamChannels: 1, leftOutputIndex: 2, rightOutputIndex: -1),
        OpusMultistreamScatterEntry(streamChannels: 1, leftOutputIndex: 3, rightOutputIndex: -1)
    ]

    public static func opusMultistreamScatterMap(channels: Int) -> [OpusMultistreamScatterEntry] {
        switch channels {
        case 6: opus51ScatterMap
        case 8: opus71ScatterMap
        default: []
        }
    }

    /// Remaps RFC 7845 Vorbis interleaved float32 frames in place to CoreAudio
    /// `MPEG_5_1_A` (6 ch) or `MPEG_7_1_C` (8 ch). Zero heap allocations.
    public static func remapVorbisToCoreAudioInPlace(
        _ buffer: UnsafeMutablePointer<Float>,
        frameCount: Int,
        channels: Int
    ) {
        guard frameCount > 0 else { return }
        switch channels {
        case 6:
            // Vorbis:    [0:FL, 1:FC, 2:FR, 3:RL, 4:RR, 5:LFE]
            // MPEG_5_1_A:[0:FL, 1:FR, 2:FC, 3:LFE, 4:RL, 5:RR]
            var frame = 0
            while frame < frameCount {
                let base = frame * 6
                let fc = buffer[base + 1]
                let fr = buffer[base + 2]
                let rl = buffer[base + 3]
                let rr = buffer[base + 4]
                let lfe = buffer[base + 5]
                buffer[base + 1] = fr
                buffer[base + 2] = fc
                buffer[base + 3] = lfe
                buffer[base + 4] = rl
                buffer[base + 5] = rr
                frame += 1
            }
        case 8:
            // Vorbis:    [0:FL, 1:FC, 2:FR, 3:SL, 4:SR, 5:RL, 6:RR, 7:LFE]
            // MPEG_7_1_C:[0:FL, 1:FR, 2:FC, 3:LFE, 4:SL, 5:SR, 6:RL, 7:RR]
            var frame = 0
            while frame < frameCount {
                let base = frame * 8
                let fc = buffer[base + 1]
                let fr = buffer[base + 2]
                let sl = buffer[base + 3]
                let sr = buffer[base + 4]
                let rl = buffer[base + 5]
                let rr = buffer[base + 6]
                let lfe = buffer[base + 7]
                buffer[base + 1] = fr
                buffer[base + 2] = fc
                buffer[base + 3] = lfe
                buffer[base + 4] = sl
                buffer[base + 5] = sr
                buffer[base + 6] = rl
                buffer[base + 7] = rr
                frame += 1
            }
        default:
            break
        }
    }

    /// Clamps `value` to `[-1.0, 1.0]` without generic witness or branching allocations.
    @inline(__always)
    public static func clampUnit(_ value: Float) -> Float {
        if value > 1.0 {
            return 1.0
        }
        if value < -1.0 {
            return -1.0
        }
        return value
    }

    /// Exact ITU-R BS.775 fold-down (`ERR-WIRE-03`):
    /// - `8 -> 6` (`MPEG_7_1_C -> MPEG_5_1_A`): `RL' = clamp(RL + 0.70710678 * SL)`, `RR' = clamp(RR + 0.70710678 * SR)`
    /// - `8 -> 2` (`MPEG_7_1_C -> Stereo`): `L = clamp(FL + 0.70710678 * FC + 0.70710678 * (SL + RL))`
    /// - `6 -> 2` (`MPEG_5_1_A -> Stereo`): `L = clamp(FL + 0.70710678 * FC + 0.70710678 * RL)`
    /// Returns `true` if a supported fold-down ran, `false` otherwise.
    @discardableResult
    public static func foldDownBS775(
        src: UnsafePointer<Float>,
        dst: UnsafeMutablePointer<Float>,
        frameCount: Int,
        inputChannels: Int,
        outputChannels: Int
    ) -> Bool {
        guard frameCount > 0 else { return true }
        switch (inputChannels, outputChannels) {
        case (8, 6):
            fold8To6(src: src, dst: dst, frameCount: frameCount)
            return true
        case (8, 2):
            fold8To2(src: src, dst: dst, frameCount: frameCount)
            return true
        case (6, 2):
            fold6To2(src: src, dst: dst, frameCount: frameCount)
            return true
        default:
            return false
        }
    }

    /// `MPEG_7_1_C` (`[FL, FR, FC, LFE, SL, SR, RL, RR]`) -> `MPEG_5_1_A` (`[FL, FR, FC, LFE, RL', RR']`).
    public static func fold8To6(src: UnsafePointer<Float>, dst: UnsafeMutablePointer<Float>, frameCount: Int) {
        let coeff = bs775Coefficient
        var frame = 0
        while frame < frameCount {
            let sBase = frame * 8
            let dBase = frame * 6
            dst[dBase] = src[sBase]
            dst[dBase + 1] = src[sBase + 1]
            dst[dBase + 2] = src[sBase + 2]
            dst[dBase + 3] = src[sBase + 3]
            dst[dBase + 4] = clampUnit(src[sBase + 6] + coeff * src[sBase + 4])
            dst[dBase + 5] = clampUnit(src[sBase + 7] + coeff * src[sBase + 5])
            frame += 1
        }
    }

    /// `MPEG_7_1_C` (`[FL, FR, FC, LFE, SL, SR, RL, RR]`) -> Stereo (`[L, R]`).
    public static func fold8To2(src: UnsafePointer<Float>, dst: UnsafeMutablePointer<Float>, frameCount: Int) {
        let coeff = bs775Coefficient
        var frame = 0
        while frame < frameCount {
            let sBase = frame * 8
            let dBase = frame * 2
            let center = coeff * src[sBase + 2]
            dst[dBase] = clampUnit(src[sBase] + center + coeff * (src[sBase + 4] + src[sBase + 6]))
            dst[dBase + 1] = clampUnit(src[sBase + 1] + center + coeff * (src[sBase + 5] + src[sBase + 7]))
            frame += 1
        }
    }

    /// `MPEG_5_1_A` (`[FL, FR, FC, LFE, RL, RR]`) -> Stereo (`[L, R]`).
    public static func fold6To2(src: UnsafePointer<Float>, dst: UnsafeMutablePointer<Float>, frameCount: Int) {
        let coeff = bs775Coefficient
        var frame = 0
        while frame < frameCount {
            let sBase = frame * 6
            let dBase = frame * 2
            let center = coeff * src[sBase + 2]
            dst[dBase] = clampUnit(src[sBase] + center + coeff * src[sBase + 4])
            dst[dBase + 1] = clampUnit(src[sBase + 1] + center + coeff * src[sBase + 5])
            frame += 1
        }
    }
}
