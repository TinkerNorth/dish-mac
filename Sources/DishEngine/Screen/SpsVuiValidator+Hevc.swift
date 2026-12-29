// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.
//
// Low-latency HEVC (ITU-T H.265 7.3.2.2.1) SPS `sps_max_num_reorder_pics = 0`
// patcher (`APP-EDGE-21`): zeroes nonzero reorder counts across all declared
// sub-layers while preserving 100% of trailing SPS payload (including HDR10
// BT.2020 PQ VUI and 4:4:4 Range Extensions) bit-for-bit identically.

import Foundation

private struct HevcSubLayerOrderingEntry {
    let maxDecPicBufferingMinus1: UInt32
    let maxNumReorderPics: UInt32
    let maxLatencyIncreasePlus1: UInt32
}

private struct HevcOrderingSlice {
    let startBit: Int
    let endBit: Int
    let entries: [HevcSubLayerOrderingEntry]
}

extension SpsVuiValidator {

    /// Ensures an HEVC SPS NAL unit (`nal_unit_type == 33`) declares
    /// `sps_max_num_reorder_pics[i] == 0` so VideoToolbox never stalls 1-4
    /// frames waiting for non-existent B-frames (`APP-EDGE-21`).
    /// Preserves all trailing bits (VUI HDR10 PQ, Range Extensions) bit-for-bit.
    package static func ensureHevcZeroReorder(_ spsNal: [UInt8]) -> [UInt8] {
        guard spsNal.count > 16, ((spsNal[0] >> 1) & 0x3F) == 33 else { return spsNal }
        let rbsp = nalToRbsp(Array(spsNal.dropFirst(2)))
        guard let stopBitPos = rbspStopBitIndex(in: rbsp) else { return spsNal }
        var reader = RbspBitReader(bytes: rbsp)
        guard let slice = locateHevcSubLayerOrdering(reader: &reader),
              slice.endBit <= stopBitPos,
              slice.entries.contains(where: { $0.maxNumReorderPics != 0 }) else
        {
            return spsNal
        }
        var writer = RbspBitWriter()
        writer.copyBits(from: rbsp, startBit: 0, bitCount: slice.startBit)
        for entry in slice.entries {
            writer.writeUE(entry.maxDecPicBufferingMinus1)
            writer.writeUE(0) // sps_max_num_reorder_pics[i] = 0
            writer.writeUE(entry.maxNumReorderPics == 0 ? entry.maxLatencyIncreasePlus1 : 0)
        }
        writer.copyBits(from: rbsp, startBit: slice.endBit, bitCount: stopBitPos - slice.endBit)
        return [spsNal[0], spsNal[1]] + rbspToNal(writer.finishRbspTrailingBits())
    }

    private static func rbspStopBitIndex(in rbsp: [UInt8]) -> Int? {
        var lastIdx = rbsp.count - 1
        while lastIdx >= 0, rbsp[lastIdx] == 0 {
            lastIdx -= 1
        }
        guard lastIdx >= 0 else { return nil }
        let trailingZeros = rbsp[lastIdx].trailingZeroBitCount
        return lastIdx * 8 + (7 - trailingZeros)
    }

    private static func locateHevcSubLayerOrdering(reader: inout RbspBitReader) -> HevcOrderingSlice? {
        guard reader.readBits(4) != nil, // sps_video_parameter_set_id
              let maxSubLayersMinus1 = reader.readBits(3),
              maxSubLayersMinus1 <= 6,
              reader.readBit() != nil, // sps_temporal_id_nesting_flag
              skipHevcProfileTierLevel(maxSubLayersMinus1: Int(maxSubLayersMinus1), reader: &reader),
              skipHevcSpsGeometry(reader: &reader),
              let orderingInfoPresent = reader.readBit() else { return nil }
        let startLayer = orderingInfoPresent == 1 ? 0 : Int(maxSubLayersMinus1)
        let startBit = reader.bitPos
        var entries: [HevcSubLayerOrderingEntry] = []
        entries.reserveCapacity(Int(maxSubLayersMinus1) - startLayer + 1)
        for _ in startLayer ... Int(maxSubLayersMinus1) {
            guard let maxDecBuf = reader.readUE(),
                  let maxReorder = reader.readUE(),
                  let maxLatency = reader.readUE() else { return nil }
            entries.append(
                HevcSubLayerOrderingEntry(
                    maxDecPicBufferingMinus1: maxDecBuf,
                    maxNumReorderPics: maxReorder,
                    maxLatencyIncreasePlus1: maxLatency
                )
            )
        }
        return HevcOrderingSlice(startBit: startBit, endBit: reader.bitPos, entries: entries)
    }

    private static func skipHevcProfileTierLevel(
        maxSubLayersMinus1: Int,
        reader: inout RbspBitReader
    ) -> Bool {
        // general_profile_space(2) + tier(1) + profile_idc(5) + compat(32) + constraint(48) + level_idc(8) = 96 bits.
        for _ in 0 ..< 3 {
            guard reader.readBits(32) != nil else { return false }
        }
        guard maxSubLayersMinus1 > 0 else { return true }
        return skipHevcSubLayerProfileTierLevel(count: maxSubLayersMinus1, reader: &reader)
    }

    private static func skipHevcSubLayerProfileTierLevel(
        count: Int,
        reader: inout RbspBitReader
    ) -> Bool {
        var profilePresent: [Bool] = []
        var levelPresent: [Bool] = []
        profilePresent.reserveCapacity(count)
        levelPresent.reserveCapacity(count)
        for _ in 0 ..< count {
            guard let pFlag = reader.readBit(), let lFlag = reader.readBit() else { return false }
            profilePresent.append(pFlag == 1)
            levelPresent.append(lFlag == 1)
        }
        for _ in count ..< 8 {
            guard reader.readBits(2) != nil else { return false } // reserved_zero_2bits[i]
        }
        return skipHevcSubLayerPayloads(profilePresent: profilePresent, levelPresent: levelPresent, reader: &reader)
    }

    private static func skipHevcSubLayerPayloads(
        profilePresent: [Bool],
        levelPresent: [Bool],
        reader: inout RbspBitReader
    ) -> Bool {
        for idx in 0 ..< profilePresent.count {
            if profilePresent[idx] {
                guard reader.readBits(32) != nil,
                      reader.readBits(32) != nil,
                      reader.readBits(24) != nil else { return false }
            }
            if levelPresent[idx], reader.readBits(8) == nil {
                return false
            }
        }
        return true
    }

    private static func skipHevcSpsGeometry(reader: inout RbspBitReader) -> Bool {
        guard reader.readUE() != nil, // sps_seq_parameter_set_id
              let chromaFmt = reader.readUE() else { return false }
        if chromaFmt == 3, reader.readBit() == nil {
            return false // separate_colour_plane_flag
        }
        guard reader.readUE() != nil, // pic_width_in_luma_samples
              reader.readUE() != nil, // pic_height_in_luma_samples
              let conformance = reader.readBit() else { return false }
        if conformance == 1 {
            for _ in 0 ..< 4 {
                guard reader.readUE() != nil else { return false }
            }
        }
        return reader.readUE() != nil // bit_depth_luma_minus8
            && reader.readUE() != nil // bit_depth_chroma_minus8
            && reader.readUE() != nil // log2_max_pic_order_cnt_lsb_minus4
    }
}
