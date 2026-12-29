// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.
//
// Red-first unit tests for pure `AudioChannelLayoutMath` (`ERR-WIRE-02`,
// `ERR-WIRE-03`, `APP-EDGE-08`, `APP-EDGE-11`, `APP-EDGE-12`) and
// `ScreenAudioFlags` channel-layout bits 2..3.

import DishCore
import Foundation
import XCTest

final class AudioChannelLayoutMathTests: XCTestCase {

    func testOpusScatterMapsTargetMpeg51AAndMpeg71CSideBeforeRear() {
        let map51 = AudioChannelLayoutMath.opusMultistreamScatterMap(channels: 6)
        XCTAssertEqual(map51.count, 4)
        XCTAssertEqual(map51[0], OpusMultistreamScatterEntry(streamChannels: 2, leftOutputIndex: 0, rightOutputIndex: 1))
        XCTAssertEqual(map51[1], OpusMultistreamScatterEntry(streamChannels: 2, leftOutputIndex: 4, rightOutputIndex: 5))
        XCTAssertEqual(map51[2], OpusMultistreamScatterEntry(streamChannels: 1, leftOutputIndex: 2, rightOutputIndex: -1))
        XCTAssertEqual(map51[3], OpusMultistreamScatterEntry(streamChannels: 1, leftOutputIndex: 3, rightOutputIndex: -1))

        // MPEG_7_1_C places Side (4, 5) BEFORE Rear (6, 7).
        let map71 = AudioChannelLayoutMath.opusMultistreamScatterMap(channels: 8)
        XCTAssertEqual(map71.count, 5)
        XCTAssertEqual(map71[0], OpusMultistreamScatterEntry(streamChannels: 2, leftOutputIndex: 0, rightOutputIndex: 1))
        XCTAssertEqual(map71[1], OpusMultistreamScatterEntry(streamChannels: 2, leftOutputIndex: 4, rightOutputIndex: 5))
        XCTAssertEqual(map71[2], OpusMultistreamScatterEntry(streamChannels: 2, leftOutputIndex: 6, rightOutputIndex: 7))
        XCTAssertEqual(map71[3], OpusMultistreamScatterEntry(streamChannels: 1, leftOutputIndex: 2, rightOutputIndex: -1))
        XCTAssertEqual(map71[4], OpusMultistreamScatterEntry(streamChannels: 1, leftOutputIndex: 3, rightOutputIndex: -1))
        XCTAssertTrue(AudioChannelLayoutMath.opusMultistreamScatterMap(channels: 2).isEmpty)
    }

    func testVorbisToCoreAudioRemapsRfc784551And71InPlace() {
        // RFC 7845 Vorbis 5.1: [FL, FC, FR, RL, RR, LFE] -> MPEG_5_1_A: [FL, FR, FC, LFE, RL, RR]
        var frame51: [Float] = [0.1, 0.2, 0.3, 0.4, 0.5, 0.6]
        frame51.withUnsafeMutableBufferPointer { buf in
            guard let base = buf.baseAddress else { return }
            AudioChannelLayoutMath.remapVorbisToCoreAudioInPlace(base, frameCount: 1, channels: 6)
        }
        XCTAssertEqual(frame51, [0.1, 0.3, 0.2, 0.6, 0.4, 0.5])

        // RFC 7845 Vorbis 7.1: [FL, FC, FR, SL, SR, RL, RR, LFE] -> MPEG_7_1_C: [FL, FR, FC, LFE, SL, SR, RL, RR]
        var frame71: [Float] = [0.1, 0.2, 0.3, 0.4, 0.5, 0.6, 0.7, 0.8]
        frame71.withUnsafeMutableBufferPointer { buf in
            guard let base = buf.baseAddress else { return }
            AudioChannelLayoutMath.remapVorbisToCoreAudioInPlace(base, frameCount: 1, channels: 8)
        }
        XCTAssertEqual(frame71, [0.1, 0.3, 0.2, 0.8, 0.4, 0.5, 0.6, 0.7])
    }

    func testBs775FoldDown8To6UsesSideBeforeRearAndExactCoefficient() {
        // MPEG_7_1_C input: [FL, FR, FC, LFE, SL, SR, RL, RR]
        let src: [Float] = [0.1, 0.2, 0.3, 0.05, 0.4, 0.2, 0.3, 0.5]
        var dst = [Float](repeating: 0, count: 6)
        let ok = src.withUnsafeBufferPointer { sBuf in
            dst.withUnsafeMutableBufferPointer { dBuf in
                guard let sBase = sBuf.baseAddress, let dBase = dBuf.baseAddress else { return false }
                return AudioChannelLayoutMath.foldDownBS775(
                    src: sBase,
                    dst: dBase,
                    frameCount: 1,
                    inputChannels: 8,
                    outputChannels: 6
                )
            }
        }
        XCTAssertTrue(ok)
        XCTAssertEqual(dst[0], 0.1, accuracy: 0.0001)
        XCTAssertEqual(dst[1], 0.2, accuracy: 0.0001)
        XCTAssertEqual(dst[2], 0.3, accuracy: 0.0001)
        XCTAssertEqual(dst[3], 0.05, accuracy: 0.0001)
        // RL' = RL + 0.70710678 * SL = 0.3 + 0.70710678 * 0.4
        XCTAssertEqual(dst[4], 0.3 + 0.70710678 * 0.4, accuracy: 0.0001)
        // RR' = RR + 0.70710678 * SR = 0.5 + 0.70710678 * 0.2
        XCTAssertEqual(dst[5], 0.5 + 0.70710678 * 0.2, accuracy: 0.0001)
    }

    func testBs775FoldDown8To2And6To2UseUniformSqrtHalfAndClamp() {
        // ERR-WIRE-03: 8->2 applies 0.70710678 to BOTH SL and RL (NOT 0.5 * RL).
        let src8: [Float] = [0.1, 0.05, 0.2, 0.9, 0.2, 0.1, 0.3, 0.4]
        var dst8 = [Float](repeating: 0, count: 2)
        src8.withUnsafeBufferPointer { sBuf in
            dst8.withUnsafeMutableBufferPointer { dBuf in
                guard let sBase = sBuf.baseAddress, let dBase = dBuf.baseAddress else { return }
                AudioChannelLayoutMath.fold8To2(src: sBase, dst: dBase, frameCount: 1)
            }
        }
        let coeff: Float = 0.70710678
        XCTAssertEqual(dst8[0], 0.1 + coeff * 0.2 + coeff * (0.2 + 0.3), accuracy: 0.0001)
        XCTAssertEqual(dst8[1], 0.05 + coeff * 0.2 + coeff * (0.1 + 0.4), accuracy: 0.0001)

        // 6->2: L = clamp(FL + 0.70710678 * FC + 0.70710678 * RL)
        let hot6: [Float] = [0.9, -0.9, 0.8, 0.0, 0.8, -0.8]
        var dst6 = [Float](repeating: 0, count: 2)
        hot6.withUnsafeBufferPointer { sBuf in
            dst6.withUnsafeMutableBufferPointer { dBuf in
                guard let sBase = sBuf.baseAddress, let dBase = dBuf.baseAddress else { return }
                AudioChannelLayoutMath.fold6To2(src: sBase, dst: dBase, frameCount: 1)
            }
        }
        XCTAssertEqual(dst6[0], 1.0, accuracy: 0.0001, "positive sum must clamp to +1.0")
        XCTAssertEqual(dst6[1], -0.9 + coeff * 0.8 - coeff * 0.8, accuracy: 0.0001)
    }

    func testAudioHeaderFlagsEncodeBits2To3ChannelLayoutAndPcm16() {
        let legacy = ScreenAudioFlags([])
        XCTAssertNil(legacy.declaredChannels, "legacy 0b00 leaves channel count to REST offer")
        let stereo = ScreenAudioFlags([.channelStereo])
        XCTAssertEqual(stereo.rawValue & 0x0C, 0x04)
        XCTAssertEqual(stereo.declaredChannels, 2)
        let layout51 = ScreenAudioFlags([.channel51, .pcm16])
        XCTAssertEqual(layout51.rawValue & 0x0C, 0x08)
        XCTAssertTrue(layout51.contains(.pcm16))
        XCTAssertEqual(layout51.declaredChannels, 6)
        let layout71 = ScreenAudioFlags([.channel71, .redundant])
        XCTAssertEqual(layout71.rawValue & 0x0C, 0x0C)
        XCTAssertTrue(layout71.contains(.redundant))
        XCTAssertEqual(layout71.declaredChannels, 8)
    }
}
