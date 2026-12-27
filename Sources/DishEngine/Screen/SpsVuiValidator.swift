// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.
//
// Low-latency H.264 SPS VUI `max_num_reorder_frames = 0` validator & patcher
// (eliminating silent 1-4 frame VideoToolbox reorder stalls both when VUI is
// absent and when VUI carries color/timing fields without bitstream restrictions).

import Foundation

/// Bit-level Exp-Golomb reader over an RBSP byte slice (emulation-prevention removed).
struct RbspBitReader {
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

/// Bit-level writer for splicing VUI `bitstream_restriction_flag = 1` +
/// `max_num_reorder_frames = 0` into an H.264 SPS RBSP and re-inserting EPB bytes.
struct RbspBitWriter {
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

/// Validates and patches H.264 SPS VUI reorder settings and builds AV1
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

    /// Ensures an H.264 SPS NAL unit sets `bitstream_restriction_flag = 1`,
    /// `max_num_reorder_frames = 0`, and minimal DPB buffering:
    /// - When `vui_parameters_present_flag == 0`, appends a minimal VUI block.
    /// - When `vui_parameters_present_flag == 1`, preserves all existing VUI
    ///   color/timing/HRD fields and splices `bitstream_restriction_flag = 1`,
    ///   `max_num_reorder_frames = 0`, and `max_dec_frame_buffering = max(1, maxRef)`
    ///   when missing or nonzero.
    static func ensureH264ZeroReorder(_ spsNal: [UInt8]) -> [UInt8] {
        guard spsNal.count > 4, (spsNal[0] & 0x1F) == 7 else { return spsNal }
        let rbsp = nalToRbsp(Array(spsNal.dropFirst()))
        var reader = RbspBitReader(bytes: rbsp)
        guard let loc = locateH264VuiFlagBit(reader: &reader),
              let vuiPresent = reader.readBit() else { return spsNal }
        let dpbSize = max(1, loc.maxNumRefFrames)
        if vuiPresent == 0 {
            return appendMinimalVui(
                nalHeader: spsNal[0],
                rbsp: rbsp,
                vuiFlagBitPos: loc.vuiFlagBitPos,
                dpbSize: dpbSize
            )
        }
        return spliceExistingVui(
            spsNal: spsNal,
            rbsp: rbsp,
            reader: &reader,
            dpbSize: dpbSize
        )
    }

    private static func appendMinimalVui(
        nalHeader: UInt8,
        rbsp: [UInt8],
        vuiFlagBitPos: Int,
        dpbSize: UInt32
    ) -> [UInt8] {
        var writer = RbspBitWriter()
        writer.copyBits(from: rbsp, startBit: 0, bitCount: vuiFlagBitPos)
        writer.writeBit(1) // vui_parameters_present_flag = 1
        writer.writeBits(0, count: 8) // aspect/overscan/signal/chroma/timing/nal_hrd/vcl_hrd/pic_struct = 0
        writeDefaultBitstreamRestriction(into: &writer, dpbSize: dpbSize)
        return [nalHeader] + rbspToNal(writer.finishRbspTrailingBits())
    }

    private static func spliceExistingVui(
        spsNal: [UInt8],
        rbsp: [UInt8],
        reader: inout RbspBitReader,
        dpbSize: UInt32
    ) -> [UInt8] {
        guard skipH264VuiBeforeRestriction(reader: &reader) else { return spsNal }
        let restrictionBitPos = reader.bitPos
        guard let restrictionPresent = reader.readBit() else { return spsNal }
        if restrictionPresent == 0 {
            var writer = RbspBitWriter()
            writer.copyBits(from: rbsp, startBit: 0, bitCount: restrictionBitPos)
            writeDefaultBitstreamRestriction(into: &writer, dpbSize: dpbSize)
            return [spsNal[0]] + rbspToNal(writer.finishRbspTrailingBits())
        }
        guard let mvOverPic = reader.readBit(),
              let maxBytes = reader.readUE(),
              let maxBits = reader.readUE(),
              let log2H = reader.readUE(),
              let log2V = reader.readUE(),
              let maxReorder = reader.readUE(),
              reader.readUE() != nil else { return spsNal }
        if maxReorder == 0 {
            return spsNal
        }
        var writer = RbspBitWriter()
        writer.copyBits(from: rbsp, startBit: 0, bitCount: restrictionBitPos)
        writer.writeBit(1) // bitstream_restriction_flag = 1
        writer.writeBit(mvOverPic)
        writer.writeUE(maxBytes)
        writer.writeUE(maxBits)
        writer.writeUE(log2H)
        writer.writeUE(log2V)
        writer.writeUE(0) // max_num_reorder_frames = 0
        writer.writeUE(dpbSize)
        return [spsNal[0]] + rbspToNal(writer.finishRbspTrailingBits())
    }

    private static func writeDefaultBitstreamRestriction(into writer: inout RbspBitWriter, dpbSize: UInt32) {
        writer.writeBit(1) // bitstream_restriction_flag = 1
        writer.writeBit(1) // motion_vectors_over_pic_boundaries_flag
        writer.writeUE(0) // max_bytes_per_pic_denom
        writer.writeUE(0) // max_bits_per_mb_denom
        writer.writeUE(16) // log2_max_mv_length_horizontal
        writer.writeUE(16) // log2_max_mv_length_vertical
        writer.writeUE(0) // max_num_reorder_frames = 0
        writer.writeUE(dpbSize) // max_dec_frame_buffering
    }

    // MARK: - H.264 VUI Traversal (ITU-T H.264 Table E-1)

    private static func skipH264VuiBeforeRestriction(reader: inout RbspBitReader) -> Bool {
        guard skipH264VuiAspectAndOverscan(reader: &reader),
              skipH264VuiSignalAndChroma(reader: &reader),
              skipH264VuiTimingAndHrd(reader: &reader),
              reader.readBit() != nil else { return false } // pic_struct_present_flag
        return true
    }

    private static func skipH264VuiAspectAndOverscan(reader: inout RbspBitReader) -> Bool {
        guard let aspectPresent = reader.readBit() else { return false }
        if aspectPresent == 1 {
            guard let aspectIdc = reader.readBits(8) else { return false }
            if aspectIdc == 255, reader.readBits(32) == nil {
                return false
            }
        }
        guard let overscanPresent = reader.readBit() else { return false }
        return overscanPresent == 0 || reader.readBit() != nil
    }

    private static func skipH264VuiSignalAndChroma(reader: inout RbspBitReader) -> Bool {
        guard let signalPresent = reader.readBit() else { return false }
        if signalPresent == 1 {
            guard reader.readBits(4) != nil, // video_format(3) + video_full_range_flag(1)
                  let colorDesc = reader.readBit() else { return false }
            if colorDesc == 1, reader.readBits(24) == nil {
                return false
            }
        }
        guard let chromaLocPresent = reader.readBit() else { return false }
        return chromaLocPresent == 0 || (reader.readUE() != nil && reader.readUE() != nil)
    }

    private static func skipH264VuiTimingAndHrd(reader: inout RbspBitReader) -> Bool {
        guard let timingPresent = reader.readBit() else { return false }
        if timingPresent == 1 {
            guard reader.readBits(32) != nil,
                  reader.readBits(32) != nil,
                  reader.readBit() != nil else { return false }
        }
        guard let nalHrdPresent = reader.readBit() else { return false }
        if nalHrdPresent == 1, !skipH264HrdParameters(reader: &reader) {
            return false
        }
        guard let vclHrdPresent = reader.readBit() else { return false }
        if vclHrdPresent == 1, !skipH264HrdParameters(reader: &reader) {
            return false
        }
        if nalHrdPresent == 1 || vclHrdPresent == 1, reader.readBit() == nil {
            return false // low_delay_hrd_flag
        }
        return true
    }

    private static func skipH264HrdParameters(reader: inout RbspBitReader) -> Bool {
        guard let cpbCntMinus1 = reader.readUE(), cpbCntMinus1 <= 31,
              reader.readBits(8) != nil else { return false } // bit_rate_scale(4) + cpb_size_scale(4)
        for _ in 0 ... cpbCntMinus1 {
            guard reader.readUE() != nil, reader.readUE() != nil, reader.readBit() != nil else { return false }
        }
        return reader.readBits(20) != nil // 4 x 5-bit delay/offset lengths
    }

    // MARK: - H.264 SPS Header Parsing

    private static func locateH264VuiFlagBit(reader: inout RbspBitReader) -> (vuiFlagBitPos: Int, maxNumRefFrames: UInt32)? {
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
        guard let maxNumRefFrames = reader.readUE(),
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
        return (reader.bitPos, maxNumRefFrames)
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
}
