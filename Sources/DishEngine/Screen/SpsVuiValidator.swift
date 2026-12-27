// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.
//
// Low-latency H.264 / HEVC SPS VUI `max_num_reorder_frames = 0` validator &
// patcher (eliminating silent 1-4 frame VideoToolbox reorder stalls when a
// host encoder omits bitstream_restriction_flag) plus AV1 Sequence Header OBU
// parser & `av1C` `CMVideoFormatDescription` builder for Apple Silicon M3+/M4+.

import CoreMedia
import Foundation

/// Bit-level Exp-Golomb reader over an RBSP byte slice (emulation-prevention removed).
private struct RbspBitReader {
    let bytes: [UInt8]
    var bitPos = 0

    var bitsRemaining: Int {
        max(0, bytes.count * 8 - bitPos)
    }

    mutating func readBit() -> UInt32? {
        guard bitPos < bytes.count * 8 else { return nil }
        let byteIdx = bitPos >> 3
        let shift = 7 - (bitPos & 7)
        bitPos += 1
        return UInt32((bytes[byteIdx] >> shift) & 1)
    }

    mutating func readBits(_ count: Int) -> UInt32? {
        guard count >= 0, count <= 32, bitPos + count <= bytes.count * 8 else { return nil }
        var val: UInt32 = 0
        for _ in 0 ..< count {
            guard let bit = readBit() else { return nil }
            val = (val << 1) | bit
        }
        return val
    }

    mutating func readUE() -> UInt32? {
        var zeros = 0
        while let bit = readBit(), bit == 0 {
            zeros += 1
            if zeros > 31 {
                return nil
            }
        }
        if zeros == 0 {
            return 0
        }
        guard let suffix = readBits(zeros) else { return nil }
        return ((1 << zeros) - 1) + suffix
    }

    mutating func skipSE() -> Bool {
        readUE() != nil
    }
}

/// Bit-level writer for appending VUI `bitstream_restriction_flag = 1` +
/// `max_num_reorder_frames = 0` to an H.264 SPS RBSP and re-inserting EPB bytes.
private struct RbspBitWriter {
    var bytes: [UInt8] = []
    private var currentByte: UInt8 = 0
    private var bitsInCurrent = 0

    mutating func writeBit(_ bit: UInt32) {
        currentByte = (currentByte << 1) | UInt8(bit & 1)
        bitsInCurrent += 1
        if bitsInCurrent == 8 {
            bytes.append(currentByte)
            currentByte = 0
            bitsInCurrent = 0
        }
    }

    mutating func writeBits(_ value: UInt32, count: Int) {
        guard count > 0 else { return }
        for shift in stride(from: count - 1, through: 0, by: -1) {
            writeBit((value >> shift) & 1)
        }
    }

    mutating func writeUE(_ value: UInt32) {
        let codeNum = value + 1
        let bits = 32 - codeNum.leadingZeroBitCount
        for _ in 0 ..< (bits - 1) {
            writeBit(0)
        }
        writeBits(codeNum, count: bits)
    }

    mutating func copyBits(from src: [UInt8], startBit: Int, bitCount: Int) {
        var reader = RbspBitReader(bytes: src, bitPos: startBit)
        var remaining = bitCount
        while remaining > 0 {
            let chunk = min(remaining, 32)
            guard let val = reader.readBits(chunk) else { break }
            writeBits(val, count: chunk)
            remaining -= chunk
        }
    }

    mutating func finishRbspTrailingBits() -> [UInt8] {
        writeBit(1)
        while bitsInCurrent != 0 {
            writeBit(0)
        }
        return bytes
    }
}

/// Validates and patches H.264 / HEVC SPS VUI reorder settings and builds AV1
/// `CMVideoFormatDescription`s from raw OBU frames.
enum SpsVuiValidator {

    /// Strips Annex-B emulation prevention bytes (`0x00 0x00 0x03` -> `0x00 0x00`).
    static func nalToRbsp(_ nal: [UInt8]) -> [UInt8] {
        var rbsp: [UInt8] = []
        rbsp.reserveCapacity(nal.count)
        var idx = 0
        while idx < nal.count {
            if idx + 2 < nal.count, nal[idx] == 0, nal[idx + 1] == 0, nal[idx + 2] == 3 {
                rbsp.append(0)
                rbsp.append(0)
                idx += 3
            } else {
                rbsp.append(nal[idx])
                idx += 1
            }
        }
        return rbsp
    }

    /// Re-inserts emulation prevention bytes (`0x00 0x00 0x00..0x03` -> `0x00 0x00 0x03 ...`).
    static func rbspToNal(_ rbsp: [UInt8]) -> [UInt8] {
        var out: [UInt8] = []
        out.reserveCapacity(rbsp.count + 8)
        var zeros = 0
        for byte in rbsp {
            if zeros == 2, byte <= 3 {
                out.append(3)
                zeros = 0
            }
            out.append(byte)
            zeros = byte == 0 ? (zeros + 1) : 0
        }
        return out
    }

    /// Inspects an H.264 SPS NAL unit; if `vui_parameters_present_flag == 0`
    /// (so `max_num_reorder_frames` is unspecified and VideoToolbox would buffer
    /// 1-4 frames), appends minimal VUI with `bitstream_restriction_flag = 1`,
    /// `max_num_reorder_frames = 0`, and `max_dec_frame_buffering = 1`.
    static func ensureH264ZeroReorder(_ spsNal: [UInt8]) -> [UInt8] {
        guard spsNal.count > 4, (spsNal[0] & 0x1F) == 7 else { return spsNal }
        let rbsp = nalToRbsp(Array(spsNal.dropFirst()))
        var reader = RbspBitReader(bytes: rbsp)
        guard let vuiFlagBitPos = locateH264VuiFlagBit(reader: &reader), let vuiPresent = reader.readBit() else { return spsNal }
        if vuiPresent == 1 {
            // VUI already present; preserve host VUI (color primaries, matrix, transfer, timing).
            return spsNal
        }
        var writer = RbspBitWriter()
        writer.copyBits(from: rbsp, startBit: 0, bitCount: vuiFlagBitPos)
        writer.writeBit(1) // vui_parameters_present_flag = 1
        writer.writeBit(0) // aspect_ratio_info_present_flag
        writer.writeBit(0) // overscan_info_present_flag
        writer.writeBit(0) // video_signal_type_present_flag
        writer.writeBit(0) // chroma_loc_info_present_flag
        writer.writeBit(0) // timing_info_present_flag
        writer.writeBit(0) // nal_hrd_parameters_present_flag
        writer.writeBit(0) // vcl_hrd_parameters_present_flag
        writer.writeBit(0) // pic_struct_present_flag
        writer.writeBit(1) // bitstream_restriction_flag = 1
        writer.writeBit(1) // motion_vectors_over_pic_boundaries_flag
        writer.writeUE(0) // max_bytes_per_pic_denom
        writer.writeUE(0) // max_bits_per_mb_denom
        writer.writeUE(16) // log2_max_mv_length_horizontal
        writer.writeUE(16) // log2_max_mv_length_vertical
        writer.writeUE(0) // max_num_reorder_frames = 0
        writer.writeUE(1) // max_dec_frame_buffering = 1
        let patchedRbsp = writer.finishRbspTrailingBits()
        return [spsNal[0]] + rbspToNal(patchedRbsp)
    }

    /// Parses an H.264 SPS RBSP up to `vui_parameters_present_flag` and returns its bit offset.
    private static func locateH264VuiFlagBit(reader: inout RbspBitReader) -> Int? {
        guard let profileIdc = reader.readBits(8),
              reader.readBits(8) != nil, // constraint flags
              reader.readBits(8) != nil, // level_idc
              reader.readUE() != nil else { return nil }
        if !skipH264HighProfileFields(profileIdc: profileIdc, reader: &reader) {
            return nil
        }
        guard reader.readUE() != nil, // log2_max_frame_num_minus4
              let pocType = reader.readUE() else { return nil }
        if !skipH264PocFields(pocType: pocType, reader: &reader) {
            return nil
        }
        guard reader.readUE() != nil, // max_num_ref_frames
              reader.readBit() != nil, // gaps_in_frame_num_value_allowed_flag
              reader.readUE() != nil, // pic_width_in_mbs_minus1
              reader.readUE() != nil, // pic_height_in_map_units_minus1
              let frameMbsOnly = reader.readBit() else { return nil }
        if frameMbsOnly == 0, reader.readBit() == nil {
            return nil
        }
        guard reader.readBit() != nil, // direct_8x8_inference_flag
              let cropping = reader.readBit() else { return nil }
        if cropping == 1 {
            for _ in 0 ..< 4 {
                guard reader.readUE() != nil else { return nil }
            }
        }
        return reader.bitPos
    }

    private static func skipH264HighProfileFields(profileIdc: UInt32, reader: inout RbspBitReader) -> Bool {
        let highProfiles: Set<UInt32> = [100, 110, 122, 244, 44, 83, 86, 118, 128, 138, 139, 134]
        guard highProfiles.contains(profileIdc) else { return true }
        guard let chromaFmt = reader.readUE() else { return false }
        if chromaFmt == 3, reader.readBit() == nil {
            return false
        }
        guard reader.readUE() != nil, // bit_depth_luma_minus8
              reader.readUE() != nil, // bit_depth_chroma_minus8
              reader.readBit() != nil, // qpprime_y_zero_transform_bypass_flag
              let seqScaling = reader.readBit() else { return false }
        if seqScaling == 1 {
            let count = chromaFmt != 3 ? 8 : 12
            for idx in 0 ..< count {
                guard let present = reader.readBit() else { return false }
                if present == 1, !skipH264ScalingList(size: idx < 6 ? 16 : 64, reader: &reader) {
                    return false
                }
            }
        }
        return true
    }

    private static func skipH264ScalingList(size: Int, reader: inout RbspBitReader) -> Bool {
        var lastScale = 8
        var nextScale = 8
        for _ in 0 ..< size {
            if nextScale != 0 {
                guard let ue = reader.readUE() else { return false }
                let delta = (ue & 1) == 1 ? Int((ue + 1) >> 1) : -Int(ue >> 1)
                nextScale = (lastScale + delta + 256) % 256
            }
            lastScale = nextScale == 0 ? lastScale : nextScale
        }
        return true
    }

    private static func skipH264PocFields(pocType: UInt32, reader: inout RbspBitReader) -> Bool {
        if pocType == 0 {
            return reader.readUE() != nil
        }
        if pocType == 1 {
            guard reader.readBit() != nil,
                  reader.skipSE(),
                  reader.skipSE(),
                  let numRef = reader.readUE() else { return false }
            for _ in 0 ..< numRef {
                guard reader.skipSE() else { return false }
            }
        }
        return true
    }

    // MARK: - AV1 Sequence Header OBU & `av1C` Format Description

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
}

// MARK: - AV1 Sequence Header OBU Parsing

extension SpsVuiValidator {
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
              let stillPicture = reader.readBit(),
              let reducedStill = reader.readBit() else { return nil }
        _ = stillPicture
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
              let maxHeightM1 = reader.readBits(Int(heightBitsM1) + 1) else { return nil }
        let width = Int32(maxWidthM1 + 1)
        let height = Int32(maxHeightM1 + 1)
        let isHigh = seqProfile >= 1
        return Av1SequenceInfo(
            width: width,
            height: height,
            seqProfile: UInt8(seqProfile),
            seqLevelIdx0: UInt8(seqLevelIdx0),
            seqTier0: UInt8(seqTier0),
            highBitdepth: isHigh,
            twelveBit: false,
            monochrome: false,
            chromaSubsamplingX: seqProfile == 1 ? 0 : 1,
            chromaSubsamplingY: seqProfile == 1 ? 0 : 1,
            chromaSamplePosition: 0,
            seqHeaderObu: fullObu
        )
    }

    private static func parseAv1OperatingPoints(reader: inout RbspBitReader) -> (level: UInt32, tier: UInt32)? {
        guard skipAv1TimingInfo(reader: &reader),
              let initialDelayPresent = reader.readBit(),
              let opCntM1 = reader.readBits(5) else { return nil }
        var firstLevel: UInt32 = 0
        var firstTier: UInt32 = 0
        for idx in 0 ... opCntM1 {
            guard let point = readAv1OperatingPoint(reader: &reader, initialDelayPresent: initialDelayPresent == 1) else {
                return nil
            }
            if idx == 0 {
                firstLevel = point.level
                firstTier = point.tier
            }
        }
        return (firstLevel, firstTier)
    }

    private static func skipAv1TimingInfo(reader: inout RbspBitReader) -> Bool {
        guard let timingPresent = reader.readBit() else { return false }
        guard timingPresent == 1 else { return true }
        guard reader.readBits(32) != nil,
              reader.readBits(32) != nil,
              let equalInterval = reader.readBit() else { return false }
        if equalInterval == 1, !skipAv1Uvlc(reader: &reader) {
            return false
        }
        guard let modelPresent = reader.readBit() else { return false }
        guard modelPresent == 1 else { return true }
        return reader.readBits(5) != nil
            && reader.readBits(32) != nil
            && reader.readBits(5) != nil
            && reader.readBits(5) != nil
    }

    private static func readAv1OperatingPoint(
        reader: inout RbspBitReader,
        initialDelayPresent: Bool
    ) -> (level: UInt32, tier: UInt32)? {
        guard reader.readBits(12) != nil,
              let level = reader.readBits(5) else { return nil }
        var tier: UInt32 = 0
        if level > 7 {
            guard let tierBit = reader.readBit() else { return nil }
            tier = tierBit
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
