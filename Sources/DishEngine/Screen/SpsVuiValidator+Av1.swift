// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.
//
// AV1 Sequence Header OBU parser (Sections 5.5.1 & 5.5.2 `color_config()`)
// and ISO BMFF `av1C` `CMVideoFormatDescription` builder for Apple Silicon
// M3+/M4+ hardware decode (8-bit SDR, Profile 0 10-bit HDR10, and 4:4:4).

import CoreMedia
import Foundation

extension SpsVuiValidator {

    struct Av1SequenceInfo: Equatable {
        let width: Int32
        let height: Int32
        let seqProfile: UInt8
        let seqLevelIdx0: UInt8
        let seqTier0: UInt8
        let highBitdepth: Bool
        let twelveBit: Bool
        let monochrome: Bool
        let chromaSubsamplingX: UInt8
        let chromaSubsamplingY: UInt8
        let chromaSamplePosition: UInt8
        let seqHeaderObu: [UInt8]
    }

    private struct Av1ColorConfig {
        let highBitdepth: Bool
        let twelveBit: Bool
        let monochrome: Bool
        let chromaSubsamplingX: UInt8
        let chromaSubsamplingY: UInt8
        let chromaSamplePosition: UInt8
    }

    private struct Av1TimingAndModel {
        let decoderModelPresent: Bool
        let bufferDelayBits: Int
    }

    /// Scans an AV1 OBU frame for `OBU_SEQUENCE_HEADER` (type 1) and returns a
    /// `CMVideoFormatDescription` carrying an ISO BMFF `av1C` atom.
    static func makeAv1FormatDescription(from obuFrame: UnsafeRawBufferPointer) -> CMVideoFormatDescription? {
        guard let info = parseAv1SequenceHeader(from: obuFrame) else { return nil }
        var av1C: [UInt8] = [
            0x81, // marker(1) | version(1)
            (info.seqProfile << 5) | (info.seqLevelIdx0 & 0x1F),
            (info.seqTier0 << 7)
                | ((info.highBitdepth ? 1 : 0) << 6)
                | ((info.twelveBit ? 1 : 0) << 5)
                | ((info.monochrome ? 1 : 0) << 4)
                | ((info.chromaSubsamplingX & 1) << 3)
                | ((info.chromaSubsamplingY & 1) << 2)
                | (info.chromaSamplePosition & 0x03),
            0x00 // initial_presentation_delay_present = 0
        ]
        av1C.append(contentsOf: info.seqHeaderObu)

        let atoms: [CFString: Any] = ["av1C" as CFString: Data(av1C)]
        let extensions: [CFString: Any] = [
            kCMFormatDescriptionExtension_SampleDescriptionExtensionAtoms: atoms
        ]
        var format: CMVideoFormatDescription?
        let status = CMVideoFormatDescriptionCreate(
            allocator: kCFAllocatorDefault,
            codecType: kCMVideoCodecType_AV1,
            width: info.width,
            height: info.height,
            extensions: extensions as CFDictionary,
            formatDescriptionOut: &format
        )
        return status == noErr ? format : nil
    }

    static func parseAv1SequenceHeader(from raw: UnsafeRawBufferPointer) -> Av1SequenceInfo? {
        let bytes = raw.bindMemory(to: UInt8.self)
        var cursor = 0
        while cursor < bytes.count {
            let obuStart = cursor
            let header = bytes[cursor]
            cursor += 1
            let obuType = (header >> 3) & 0x0F
            let hasExt = (header & 0x04) != 0
            let hasSize = (header & 0x02) != 0
            if hasExt {
                guard cursor < bytes.count else { return nil }
                cursor += 1
            }
            let payloadSize: Int
            if hasSize {
                guard let (size, consumed) = readLeb128(bytes, at: cursor) else { return nil }
                cursor += consumed
                payloadSize = Int(size)
            } else {
                payloadSize = bytes.count - cursor
            }
            guard payloadSize >= 0, cursor + payloadSize <= bytes.count else { return nil }
            let obuEnd = cursor + payloadSize
            if obuType == 1 {
                let payload = Array(bytes[cursor ..< obuEnd])
                let fullObu = Array(bytes[obuStart ..< obuEnd])
                return decodeAv1SequencePayload(payload, fullObu: fullObu)
            }
            cursor = obuEnd
        }
        return nil
    }

    private static func readLeb128(_ bytes: UnsafeBufferPointer<UInt8>, at start: Int) -> (UInt64, Int)? {
        var value: UInt64 = 0
        for idx in 0 ..< 8 {
            guard start + idx < bytes.count else { return nil }
            let byte = bytes[start + idx]
            value |= UInt64(byte & 0x7F) << (idx * 7)
            if (byte & 0x80) == 0 {
                return (value, idx + 1)
            }
        }
        return nil
    }

    private static func decodeAv1SequencePayload(_ payload: [UInt8], fullObu: [UInt8]) -> Av1SequenceInfo? {
        var reader = RbspBitReader(bytes: payload)
        guard let seqProfile = reader.readBits(3),
              reader.readBit() != nil, // still_picture
              let reducedStill = reader.readBit() else { return nil }
        let seqLevelIdx0: UInt32
        var seqTier0: UInt32 = 0
        if reducedStill == 1 {
            guard let level = reader.readBits(5) else { return nil }
            seqLevelIdx0 = level
        } else {
            guard let (level, tier) = parseAv1OperatingPoints(reader: &reader) else { return nil }
            seqLevelIdx0 = level
            seqTier0 = tier
        }
        guard let widthBitsM1 = reader.readBits(4),
              let heightBitsM1 = reader.readBits(4),
              let maxWidthM1 = reader.readBits(Int(widthBitsM1) + 1),
              let maxHeightM1 = reader.readBits(Int(heightBitsM1) + 1),
              skipAv1CodingTools(reader: &reader, reducedStill: reducedStill == 1),
              let color = parseAv1ColorConfig(reader: &reader, seqProfile: seqProfile) else { return nil }
        return Av1SequenceInfo(
            width: Int32(maxWidthM1 + 1),
            height: Int32(maxHeightM1 + 1),
            seqProfile: UInt8(seqProfile),
            seqLevelIdx0: UInt8(seqLevelIdx0),
            seqTier0: UInt8(seqTier0),
            highBitdepth: color.highBitdepth,
            twelveBit: color.twelveBit,
            monochrome: color.monochrome,
            chromaSubsamplingX: color.chromaSubsamplingX,
            chromaSubsamplingY: color.chromaSubsamplingY,
            chromaSamplePosition: color.chromaSamplePosition,
            seqHeaderObu: fullObu
        )
    }

    private static func skipAv1CodingTools(reader: inout RbspBitReader, reducedStill: Bool) -> Bool {
        if !reducedStill {
            guard let frameIdPresent = reader.readBit() else { return false }
            if frameIdPresent == 1, reader.readBits(7) == nil {
                return false // delta_frame_id_length_minus_2(4) + additional_frame_id_length_minus_1(3)
            }
        }
        guard reader.readBits(3) != nil else { return false } // use_128x128 + filter_intra + intra_edge_filter
        if !reducedStill, !skipAv1NonReducedTools(reader: &reader) {
            return false
        }
        return reader.readBits(3) != nil // enable_superres + enable_cdef + enable_restoration
    }

    private static func skipAv1NonReducedTools(reader: inout RbspBitReader) -> Bool {
        guard reader.readBits(4) != nil, // interintra + masked + warped + dual_filter
              let orderHint = reader.readBit() else { return false }
        if orderHint == 1, reader.readBits(2) == nil {
            return false // jnt_comp + ref_frame_mvs
        }
        guard let chooseScreenTools = reader.readBit() else { return false }
        let forceScreenTools: UInt32
        if chooseScreenTools == 1 {
            forceScreenTools = 2
        } else {
            guard let forced = reader.readBit() else { return false }
            forceScreenTools = forced
        }
        if forceScreenTools > 0 {
            guard let chooseIntMv = reader.readBit() else { return false }
            if chooseIntMv == 0, reader.readBit() == nil {
                return false
            }
        }
        if orderHint == 1, reader.readBits(3) == nil {
            return false // order_hint_bits_minus_1
        }
        return true
    }

    private static func parseAv1ColorConfig(reader: inout RbspBitReader, seqProfile: UInt32) -> Av1ColorConfig? {
        guard let highBitdepthBit = reader.readBit() else { return nil }
        let highBitdepth = highBitdepthBit == 1
        var twelveBit = false
        if seqProfile == 2, highBitdepth {
            guard let bit = reader.readBit() else { return nil }
            twelveBit = bit == 1
        }
        let monochrome: Bool
        if seqProfile == 1 {
            monochrome = false
        } else {
            guard let monoBit = reader.readBit() else { return nil }
            monochrome = monoBit == 1
        }
        guard let desc = readAv1ColorDescription(reader: &reader) else { return nil }
        return finishAv1ColorConfig(
            reader: &reader,
            seqProfile: seqProfile,
            highBitdepth: highBitdepth,
            twelveBit: twelveBit,
            monochrome: monochrome,
            colorDesc: desc
        )
    }

    private static func finishAv1ColorConfig(
        reader: inout RbspBitReader,
        seqProfile: UInt32,
        highBitdepth: Bool,
        twelveBit: Bool,
        monochrome: Bool,
        colorDesc: (primaries: UInt32, transfer: UInt32, matrix: UInt32)
    ) -> Av1ColorConfig? {
        if monochrome {
            guard reader.readBit() != nil else { return nil }
            return Av1ColorConfig(
                highBitdepth: highBitdepth,
                twelveBit: twelveBit,
                monochrome: true,
                chromaSubsamplingX: 1,
                chromaSubsamplingY: 1,
                chromaSamplePosition: 0
            )
        }
        if colorDesc.primaries == 1, colorDesc.transfer == 13, colorDesc.matrix == 0 {
            return Av1ColorConfig(
                highBitdepth: highBitdepth,
                twelveBit: twelveBit,
                monochrome: false,
                chromaSubsamplingX: 0,
                chromaSubsamplingY: 0,
                chromaSamplePosition: 0
            )
        }
        guard reader.readBit() != nil,
              let sub = readAv1ChromaSubsampling(reader: &reader, seqProfile: seqProfile, is12Bit: highBitdepth && twelveBit) else
        {
            return nil
        }
        return Av1ColorConfig(
            highBitdepth: highBitdepth,
            twelveBit: twelveBit,
            monochrome: false,
            chromaSubsamplingX: sub.x,
            chromaSubsamplingY: sub.y,
            chromaSamplePosition: sub.pos
        )
    }

    private static func readAv1ColorDescription(
        reader: inout RbspBitReader
    ) -> (primaries: UInt32, transfer: UInt32, matrix: UInt32)? {
        guard let present = reader.readBit() else { return nil }
        guard present == 1 else { return (2, 2, 2) }
        guard let primaries = reader.readBits(8),
              let transfer = reader.readBits(8),
              let matrix = reader.readBits(8) else { return nil }
        return (primaries, transfer, matrix)
    }

    private static func readAv1ChromaSubsampling(
        reader: inout RbspBitReader,
        seqProfile: UInt32,
        is12Bit: Bool
    ) -> (x: UInt8, y: UInt8, pos: UInt8)? {
        let subX: UInt8
        let subY: UInt8
        if seqProfile == 0 {
            subX = 1
            subY = 1
        } else if seqProfile == 1 {
            subX = 0
            subY = 0
        } else if is12Bit {
            guard let xBit = reader.readBit() else { return nil }
            subX = UInt8(xBit)
            if xBit == 1 {
                guard let yBit = reader.readBit() else { return nil }
                subY = UInt8(yBit)
            } else {
                subY = 0
            }
        } else {
            subX = 1
            subY = 0
        }
        var samplePos: UInt8 = 0
        if subX == 1, subY == 1 {
            guard let pos = reader.readBits(2) else { return nil }
            samplePos = UInt8(pos)
        }
        return (subX, subY, samplePos)
    }

    private static func parseAv1OperatingPoints(reader: inout RbspBitReader) -> (level: UInt32, tier: UInt32)? {
        guard let timing = skipAv1TimingInfo(reader: &reader),
              let initialDelayPresent = reader.readBit(),
              let opCntM1 = reader.readBits(5) else { return nil }
        var firstLevel: UInt32 = 0
        var firstTier: UInt32 = 0
        for idx in 0 ... opCntM1 {
            guard let point = readAv1OperatingPoint(
                reader: &reader,
                timing: timing,
                initialDelayPresent: initialDelayPresent == 1
            ) else { return nil }
            if idx == 0 {
                firstLevel = point.level
                firstTier = point.tier
            }
        }
        return (firstLevel, firstTier)
    }

    private static func skipAv1TimingInfo(reader: inout RbspBitReader) -> Av1TimingAndModel? {
        guard let timingPresent = reader.readBit() else { return nil }
        guard timingPresent == 1 else {
            return Av1TimingAndModel(decoderModelPresent: false, bufferDelayBits: 0)
        }
        guard reader.readBits(32) != nil,
              reader.readBits(32) != nil,
              let equalInterval = reader.readBit() else { return nil }
        if equalInterval == 1, !skipAv1Uvlc(reader: &reader) {
            return nil
        }
        guard let modelPresent = reader.readBit() else { return nil }
        guard modelPresent == 1 else {
            return Av1TimingAndModel(decoderModelPresent: false, bufferDelayBits: 0)
        }
        guard let delayLenM1 = reader.readBits(5),
              reader.readBits(32) != nil,
              reader.readBits(5) != nil,
              reader.readBits(5) != nil else { return nil }
        return Av1TimingAndModel(decoderModelPresent: true, bufferDelayBits: Int(delayLenM1) + 1)
    }

    private static func readAv1OperatingPoint(
        reader: inout RbspBitReader,
        timing: Av1TimingAndModel,
        initialDelayPresent: Bool
    ) -> (level: UInt32, tier: UInt32)? {
        guard reader.readBits(12) != nil,
              let level = reader.readBits(5) else { return nil }
        var tier: UInt32 = 0
        if level > 7 {
            guard let tierBit = reader.readBit() else { return nil }
            tier = tierBit
        }
        if timing.decoderModelPresent {
            guard let hasModel = reader.readBit() else { return nil }
            if hasModel == 1 {
                guard reader.readBits(timing.bufferDelayBits) != nil,
                      reader.readBits(timing.bufferDelayBits) != nil,
                      reader.readBit() != nil else { return nil }
            }
        }
        if initialDelayPresent, let hasDelay = reader.readBit(), hasDelay == 1 {
            guard reader.readBits(4) != nil else { return nil }
        }
        return (level, tier)
    }

    private static func skipAv1Uvlc(reader: inout RbspBitReader) -> Bool {
        var zeros = 0
        while let bit = reader.readBit(), bit == 0 {
            zeros += 1
            if zeros >= 32 {
                return true
            }
        }
        return reader.readBits(zeros) != nil
    }
}
