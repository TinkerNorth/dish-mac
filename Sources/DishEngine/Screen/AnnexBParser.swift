// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.
//
// Annex B NAL-unit splitter and AVCC/HVCC length-prefixed CMSampleBuffer
// builder for H.264 and HEVC frames delivered on the protocol-6 media lane.

import CoreMedia
import DishCore
import Foundation

/// Parsed NAL units of one Annex B encoded access unit.
struct ParsedAnnexBFrame {
    var vps: [[UInt8]] = []
    var sps: [[UInt8]] = []
    var pps: [[UInt8]] = []
    /// Non-parameter-set NAL units in wire order, ready for 4-byte length prefixing.
    var vclNals: [Range<Int>] = []

    var hasH264ParameterSets: Bool {
        !sps.isEmpty && !pps.isEmpty
    }

    var hasHevcParameterSets: Bool {
        !vps.isEmpty && !sps.isEmpty && !pps.isEmpty
    }

    mutating func reset() {
        vps.removeAll(keepingCapacity: true)
        sps.removeAll(keepingCapacity: true)
        pps.removeAll(keepingCapacity: true)
        vclNals.removeAll(keepingCapacity: true)
    }
}

/// Converts Annex B H.264 / HEVC byte streams into VideoToolbox format
/// descriptions and length-prefixed `CMSampleBuffer`s.
enum AnnexBParser {

    /// Split an Annex B `UnsafeRawBufferPointer` directly into a reusable
    /// `ParsedAnnexBFrame` without allocating per-frame arrays.
    static func parse(_ raw: UnsafeRawBufferPointer, codec: ScreenVideoCodec, into result: inout ParsedAnnexBFrame) {
        parse(raw.bindMemory(to: UInt8.self), codec: codec, into: &result)
    }

    /// Split an Annex B `UnsafeRawBufferPointer` directly without intermediate copies.
    static func parse(_ raw: UnsafeRawBufferPointer, codec: ScreenVideoCodec) -> ParsedAnnexBFrame {
        var result = ParsedAnnexBFrame()
        parse(raw.bindMemory(to: UInt8.self), codec: codec, into: &result)
        return result
    }

    /// Split an Annex B `Data` buffer directly without an intermediate `[UInt8]` copy.
    static func parse(_ data: Data, codec: ScreenVideoCodec) -> ParsedAnnexBFrame {
        data.withUnsafeBytes { raw in
            var result = ParsedAnnexBFrame()
            parse(raw.bindMemory(to: UInt8.self), codec: codec, into: &result)
            return result
        }
    }

    /// Split an Annex B `[UInt8]` buffer (`0x00 0x00 0x01` or `0x00 0x00 0x00 0x01`)
    /// into parameter sets and VCL NAL byte ranges.
    static func parse(_ bytes: [UInt8], codec: ScreenVideoCodec) -> ParsedAnnexBFrame {
        bytes.withUnsafeBufferPointer { buf in
            var result = ParsedAnnexBFrame()
            parse(buf, codec: codec, into: &result)
            return result
        }
    }

    private static func parse(_ bytes: UnsafeBufferPointer<UInt8>, codec: ScreenVideoCodec, into result: inout ParsedAnnexBFrame) {
        result.reset()
        let count = bytes.count
        var cursor = 0
        while let start = findStartCode(in: bytes, from: cursor, count: count) {
            let nalStart = start.payloadStart
            let nextStart = findStartCode(in: bytes, from: nalStart, count: count)?.codeStart ?? count
            let nalEnd = trimTrailingZeros(in: bytes, start: nalStart, end: nextStart)
            if nalEnd > nalStart {
                classify(
                    bytes: bytes,
                    range: nalStart ..< nalEnd,
                    codec: codec,
                    into: &result
                )
            }
            cursor = nextStart
        }
    }

    /// Build a `CMVideoFormatDescription` from extracted H.264 SPS/PPS sets.
    static func makeH264FormatDescription(sps: [[UInt8]], pps: [[UInt8]]) -> CMVideoFormatDescription? {
        let allSets = sps + pps
        guard !sps.isEmpty, !pps.isEmpty else { return nil }
        return withParameterSetPointers(allSets) { pointers, sizes in
            var format: CMVideoFormatDescription?
            let status = CMVideoFormatDescriptionCreateFromH264ParameterSets(
                allocator: kCFAllocatorDefault,
                parameterSetCount: allSets.count,
                parameterSetPointers: pointers,
                parameterSetSizes: sizes,
                nalUnitHeaderLength: 4,
                formatDescriptionOut: &format
            )
            return status == noErr ? format : nil
        }
    }

    /// Build a `CMVideoFormatDescription` from extracted HEVC VPS/SPS/PPS sets.
    static func makeHevcFormatDescription(vps: [[UInt8]], sps: [[UInt8]], pps: [[UInt8]]) -> CMVideoFormatDescription? {
        let allSets = vps + sps + pps
        guard !vps.isEmpty, !sps.isEmpty, !pps.isEmpty else { return nil }
        return withParameterSetPointers(allSets) { pointers, sizes in
            var format: CMVideoFormatDescription?
            let status = CMVideoFormatDescriptionCreateFromHEVCParameterSets(
                allocator: kCFAllocatorDefault,
                parameterSetCount: allSets.count,
                parameterSetPointers: pointers,
                parameterSetSizes: sizes,
                nalUnitHeaderLength: 4,
                extensions: nil,
                formatDescriptionOut: &format
            )
            return status == noErr ? format : nil
        }
    }
}

extension AnnexBParser {

    /// Pack VCL NALs directly from an `UnsafeRawBufferPointer` (zero intermediate `Data` copy).
    static func makeSampleBuffer(
        from raw: UnsafeRawBufferPointer,
        vclNals: [Range<Int>],
        format: CMVideoFormatDescription,
        frameNumber: UInt32,
        presentationTimeUs: Int64? = nil,
        frameIntervalUs: Int64? = nil
    ) -> CMSampleBuffer? {
        makeSampleBuffer(
            from: raw.bindMemory(to: UInt8.self),
            vclNals: vclNals,
            format: format,
            frameNumber: frameNumber,
            presentationTimeUs: presentationTimeUs,
            frameIntervalUs: frameIntervalUs
        )
    }

    /// Pack a raw frame buffer (e.g. AV1 OBU access unit) directly into a `CMSampleBuffer`.
    static func makeRawSampleBuffer(
        from raw: UnsafeRawBufferPointer,
        format: CMVideoFormatDescription,
        frameNumber: UInt32,
        presentationTimeUs: Int64? = nil,
        frameIntervalUs: Int64? = nil
    ) -> CMSampleBuffer? {
        guard let blockBuffer = makeCopiedBlockBuffer(from: raw) else { return nil }
        return wrapBlockBuffer(
            blockBuffer,
            byteCount: raw.count,
            format: format,
            frameNumber: frameNumber,
            presentationTimeUs: presentationTimeUs,
            frameIntervalUs: frameIntervalUs
        )
    }

    private static func makeCopiedBlockBuffer(from raw: UnsafeRawBufferPointer) -> CMBlockBuffer? {
        guard !raw.isEmpty, let srcBase = raw.baseAddress else { return nil }
        var blockBuffer: CMBlockBuffer?
        let allocStatus = CMBlockBufferCreateWithMemoryBlock(
            allocator: kCFAllocatorDefault,
            memoryBlock: nil,
            blockLength: raw.count,
            blockAllocator: kCFAllocatorDefault,
            customBlockSource: nil,
            offsetToData: 0,
            dataLength: raw.count,
            flags: kCMBlockBufferAssureMemoryNowFlag,
            blockBufferOut: &blockBuffer
        )
        guard allocStatus == kCMBlockBufferNoErr, let blockBuffer else { return nil }
        var dataPtr: UnsafeMutablePointer<CChar>?
        var lengthAtOffset = 0
        guard CMBlockBufferGetDataPointer(
                  blockBuffer,
                  atOffset: 0,
                  lengthAtOffsetOut: &lengthAtOffset,
                  totalLengthOut: nil,
                  dataPointerOut: &dataPtr
              ) == kCMBlockBufferNoErr,
              let dataPtr,
              lengthAtOffset >= raw.count else { return nil }
        UnsafeMutableRawPointer(dataPtr).copyMemory(from: srcBase, byteCount: raw.count)
        return blockBuffer
    }

    private static func wrapBlockBuffer(
        _ blockBuffer: CMBlockBuffer,
        byteCount: Int,
        format: CMVideoFormatDescription,
        frameNumber: UInt32,
        presentationTimeUs: Int64?,
        frameIntervalUs: Int64?
    ) -> CMSampleBuffer? {
        var timing = makeTimingInfo(
            frameNumber: frameNumber,
            presentationTimeUs: presentationTimeUs,
            frameIntervalUs: frameIntervalUs
        )
        var sampleSize = byteCount
        var sampleBuffer: CMSampleBuffer?
        let createStatus = CMSampleBufferCreateReady(
            allocator: kCFAllocatorDefault,
            dataBuffer: blockBuffer,
            formatDescription: format,
            sampleCount: 1,
            sampleTimingEntryCount: 1,
            sampleTimingArray: &timing,
            sampleSizeEntryCount: 1,
            sampleSizeArray: &sampleSize,
            sampleBufferOut: &sampleBuffer
        )
        return createStatus == noErr ? sampleBuffer : nil
    }

    /// Pack VCL NALs directly from `Data` without an intermediate `[UInt8]` copy.
    static func makeSampleBuffer(
        from data: Data,
        vclNals: [Range<Int>],
        format: CMVideoFormatDescription,
        frameNumber: UInt32,
        presentationTimeUs: Int64? = nil,
        frameIntervalUs: Int64? = nil
    ) -> CMSampleBuffer? {
        data.withUnsafeBytes { raw in
            makeSampleBuffer(
                from: raw.bindMemory(to: UInt8.self),
                vclNals: vclNals,
                format: format,
                frameNumber: frameNumber,
                presentationTimeUs: presentationTimeUs,
                frameIntervalUs: frameIntervalUs
            )
        }
    }

    /// Pack VCL NALs as 4-byte big-endian AVCC/HVCC length-prefixed data into
    /// a `CMSampleBuffer` ready for `VTDecompressionSessionDecodeFrame`.
    static func makeSampleBuffer(
        from bytes: [UInt8],
        vclNals: [Range<Int>],
        format: CMVideoFormatDescription,
        frameNumber: UInt32,
        presentationTimeUs: Int64? = nil,
        frameIntervalUs: Int64? = nil
    ) -> CMSampleBuffer? {
        bytes.withUnsafeBufferPointer { buf in
            makeSampleBuffer(
                from: buf,
                vclNals: vclNals,
                format: format,
                frameNumber: frameNumber,
                presentationTimeUs: presentationTimeUs,
                frameIntervalUs: frameIntervalUs
            )
        }
    }

    private static func makeSampleBuffer(
        from bytes: UnsafeBufferPointer<UInt8>,
        vclNals: [Range<Int>],
        format: CMVideoFormatDescription,
        frameNumber: UInt32,
        presentationTimeUs: Int64?,
        frameIntervalUs: Int64?
    ) -> CMSampleBuffer? {
        guard let (blockBuffer, totalBytes) = makeLengthPrefixedBlock(from: bytes, vclNals: vclNals) else { return nil }
        var timing = makeTimingInfo(
            frameNumber: frameNumber,
            presentationTimeUs: presentationTimeUs,
            frameIntervalUs: frameIntervalUs
        )
        var sampleSize = totalBytes
        var sampleBuffer: CMSampleBuffer?
        let createStatus = CMSampleBufferCreateReady(
            allocator: kCFAllocatorDefault,
            dataBuffer: blockBuffer,
            formatDescription: format,
            sampleCount: 1,
            sampleTimingEntryCount: 1,
            sampleTimingArray: &timing,
            sampleSizeEntryCount: 1,
            sampleSizeArray: &sampleSize,
            sampleBufferOut: &sampleBuffer
        )
        return createStatus == noErr ? sampleBuffer : nil
    }

    private static func makeTimingInfo(
        frameNumber: UInt32,
        presentationTimeUs: Int64?,
        frameIntervalUs: Int64?
    ) -> CMSampleTimingInfo {
        if let ptsUs = presentationTimeUs {
            let duration = frameIntervalUs.map { CMTime(value: max(1, $0), timescale: 1_000_000) } ?? .invalid
            return CMSampleTimingInfo(
                duration: duration,
                presentationTimeStamp: CMTime(value: ptsUs, timescale: 1_000_000),
                decodeTimeStamp: .invalid
            )
        }
        return CMSampleTimingInfo(
            duration: .invalid,
            presentationTimeStamp: CMTime(value: Int64(frameNumber), timescale: 90000),
            decodeTimeStamp: .invalid
        )
    }

    private static func makeLengthPrefixedBlock(
        from bytes: UnsafeBufferPointer<UInt8>,
        vclNals: [Range<Int>]
    ) -> (CMBlockBuffer, Int)? {
        let totalBytes = vclNals.reduce(0) { $0 + 4 + $1.count }
        guard !vclNals.isEmpty, totalBytes > 0, let srcBase = bytes.baseAddress else { return nil }
        var blockBuffer: CMBlockBuffer?
        let allocStatus = CMBlockBufferCreateWithMemoryBlock(
            allocator: kCFAllocatorDefault,
            memoryBlock: nil,
            blockLength: totalBytes,
            blockAllocator: kCFAllocatorDefault,
            customBlockSource: nil,
            offsetToData: 0,
            dataLength: totalBytes,
            flags: kCMBlockBufferAssureMemoryNowFlag,
            blockBufferOut: &blockBuffer
        )
        guard allocStatus == kCMBlockBufferNoErr, let blockBuffer else { return nil }
        var dataPtr: UnsafeMutablePointer<CChar>?
        var lengthAtOffset = 0
        guard CMBlockBufferGetDataPointer(
                  blockBuffer,
                  atOffset: 0,
                  lengthAtOffsetOut: &lengthAtOffset,
                  totalLengthOut: nil,
                  dataPointerOut: &dataPtr
              ) == kCMBlockBufferNoErr,
              let dataPtr,
              lengthAtOffset >= totalBytes else { return nil }

        let dst = UnsafeMutableRawPointer(dataPtr).assumingMemoryBound(to: UInt8.self)
        var offset = 0
        for range in vclNals {
            let len = UInt32(range.count)
            dst[offset] = UInt8((len >> 24) & 0xFF)
            dst[offset + 1] = UInt8((len >> 16) & 0xFF)
            dst[offset + 2] = UInt8((len >> 8) & 0xFF)
            dst[offset + 3] = UInt8(len & 0xFF)
            offset += 4
            dst.advanced(by: offset).update(from: srcBase.advanced(by: range.lowerBound), count: range.count)
            offset += range.count
        }
        return (blockBuffer, totalBytes)
    }

    // MARK: - Helpers

    private static func findStartCode(
        in bytes: UnsafeBufferPointer<UInt8>,
        from index: Int,
        count: Int
    ) -> (codeStart: Int, payloadStart: Int)? {
        var pos = index
        while pos + 3 <= count {
            if bytes[pos] == 0, bytes[pos + 1] == 0 {
                if bytes[pos + 2] == 1 {
                    return (pos, pos + 3)
                }
                if pos + 3 < count, bytes[pos + 2] == 0, bytes[pos + 3] == 1 {
                    return (pos, pos + 4)
                }
            }
            pos += 1
        }
        return nil
    }

    private static func trimTrailingZeros(in bytes: UnsafeBufferPointer<UInt8>, start: Int, end: Int) -> Int {
        var trimmed = end
        while trimmed > start, bytes[trimmed - 1] == 0 {
            trimmed -= 1
        }
        return trimmed
    }

    private static func classify(
        bytes: UnsafeBufferPointer<UInt8>,
        range: Range<Int>,
        codec: ScreenVideoCodec,
        into parsed: inout ParsedAnnexBFrame
    ) {
        let header = bytes[range.lowerBound]
        switch codec {
        case .h264:
            let nalType = header & 0x1F
            switch nalType {
            case 7: parsed.sps.append(Array(bytes[range]))
            case 8: parsed.pps.append(Array(bytes[range]))
            case 6, 9: break // SEI / AUD skipped
            default: parsed.vclNals.append(range)
            }
        case .hevc:
            let nalType = (header >> 1) & 0x3F
            switch nalType {
            case 32: parsed.vps.append(Array(bytes[range]))
            case 33: parsed.sps.append(Array(bytes[range]))
            case 34: parsed.pps.append(Array(bytes[range]))
            case 35, 39, 40: break // AUD / SEI skipped
            default: parsed.vclNals.append(range)
            }
        case .av1, .pyrowave:
            parsed.vclNals.append(range)
        }
    }
}

extension AnnexBParser {
    static func withParameterSetPointers<R>(
        _ sets: [[UInt8]],
        body: (UnsafePointer<UnsafePointer<UInt8>>, UnsafePointer<Int>) -> R?
    ) -> R? {
        var pointers: [UnsafePointer<UInt8>] = []
        pointers.reserveCapacity(sets.count)
        let sizes = sets.map(\.count)
        func recurse(_ idx: Int) -> R? {
            if idx == sets.count {
                return pointers.withUnsafeBufferPointer { ptrBuf in
                    sizes.withUnsafeBufferPointer { sizeBuf in
                        guard let ptrBase = ptrBuf.baseAddress, let sizeBase = sizeBuf.baseAddress else {
                            return nil
                        }
                        return body(ptrBase, sizeBase)
                    }
                }
            }
            return sets[idx].withUnsafeBufferPointer { buf in
                guard let base = buf.baseAddress else {
                    return recurse(idx + 1)
                }
                pointers.append(base)
                return recurse(idx + 1)
            }
        }
        return recurse(0)
    }
}
