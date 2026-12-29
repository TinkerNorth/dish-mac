// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.
//
// Regression unit tests covering P1-4 (H.264 VUI splice + AV1 10-bit color_config),
// P1-5 (5.1/7.1 OpusHead RFC 7845 + AudioToolbox surround decode), P1-6 (multi-button
// mouse hold + lock-free ClientRef), P1-8 (non-blocking Moonlight teardown), and
// P2 (UTF-8 scalar-boundary clipboard splitting).

import AudioToolbox
import CoreMedia
import DishCore
import Foundation
import XCTest
@testable import DishEngine

private final class MultiButtonRecordingSink: PlayInputSink, @unchecked Sendable {
    var buttonHistory: [(down: Bool, button: UInt8, active: PointerButtonMask)] = []
    var scrollHistory: [(v: Int16, h: Int16, active: PointerButtonMask)] = []

    func sendKeyboard(_: KeyboardPacket) {}
    func sendText(_: String) {}
    func sendPointerAbs(_: PointerAbsPacket) {}
    func sendPointerRel(_: PointerRelPacket) {}

    func sendScroll(vertical: Int16, horizontal: Int16, activeButtons: PointerButtonMask) {
        scrollHistory.append((vertical, horizontal, activeButtons))
    }

    func sendMouseButton(down: Bool, button: UInt8, activeButtons: PointerButtonMask) {
        buttonHistory.append((down, button, activeButtons))
    }

    func sendSessionMode(_: ScreenSessionMode) {}
    func sendClipboardText(_: String) {}
}

final class AdversarialAuditP1RegressionTests: XCTestCase {

    // MARK: - P1-4: H.264 VUI zero-reorder splice preserving color & timing + AV1 10-bit color_config

    func testH264VuiSplicePreservesColorAndTimingWhenVuiPresentWithoutRestrictions() {
        let sps = buildTestH264Sps(
            vuiPresent: true,
            includeColorAndTiming: true,
            restrictionPresent: false,
            maxReorder: 0
        )
        let patched = SpsVuiValidator.ensureH264ZeroReorder(sps)
        XCTAssertNotEqual(patched, sps, "SPS with VUI but no bitstream_restriction_flag must be patched")

        let fields = parseTestH264VuiTail(patched)
        XCTAssertEqual(fields?.vuiPresent, 1)
        XCTAssertEqual(fields?.colorPrimaries, 1) // BT.709 preserved
        XCTAssertEqual(fields?.transferCharacteristics, 1)
        XCTAssertEqual(fields?.matrixCoefficients, 1)
        XCTAssertEqual(fields?.numUnitsInTick, 1)
        XCTAssertEqual(fields?.timeScale, 120)
        XCTAssertEqual(fields?.restrictionPresent, 1)
        XCTAssertEqual(fields?.maxNumReorderFrames, 0)
        XCTAssertEqual(fields?.maxDecFrameBuffering, 1)
    }

    func testH264VuiSpliceClampsNonZeroReorderToZeroAndLeavesZeroUntouched() {
        let withReorder = buildTestH264Sps(
            vuiPresent: true,
            includeColorAndTiming: true,
            restrictionPresent: true,
            maxReorder: 4
        )
        let patched = SpsVuiValidator.ensureH264ZeroReorder(withReorder)
        let fields = parseTestH264VuiTail(patched)
        XCTAssertEqual(fields?.colorPrimaries, 1)
        XCTAssertEqual(fields?.timeScale, 120)
        XCTAssertEqual(fields?.restrictionPresent, 1)
        XCTAssertEqual(fields?.maxNumReorderFrames, 0)

        // Already zero-reorder SPS must be returned byte-for-byte unchanged.
        XCTAssertEqual(SpsVuiValidator.ensureH264ZeroReorder(patched), patched)
    }

    func testAv1ColorConfigParsesProfile0TenBitHdr10AndProfile1Chroma444() throws {
        // Profile 0, 10-bit HDR10 (high_bitdepth=1, BT.2020/PQ/BT.2020_NCL, 4:2:0, sample_pos=2)
        let hdr10Obu = buildAv1SequenceHeaderObu(Av1TestConfig(
            profile: 0,
            width: 3840,
            height: 2160,
            highBitdepth: true,
            monochrome: false,
            primaries: 9,
            transfer: 16,
            matrix: 9,
            chromaSamplePos: 2
        ))
        let hdrInfo = try XCTUnwrap(hdr10Obu.withUnsafeBytes { SpsVuiValidator.parseAv1SequenceHeader(from: $0) })
        XCTAssertEqual(hdrInfo.width, 3840)
        XCTAssertEqual(hdrInfo.height, 2160)
        XCTAssertEqual(hdrInfo.seqProfile, 0)
        XCTAssertTrue(hdrInfo.highBitdepth, "Profile 0 10-bit HDR10 must report highBitdepth = true")
        XCTAssertFalse(hdrInfo.twelveBit)
        XCTAssertFalse(hdrInfo.monochrome)
        XCTAssertEqual(hdrInfo.chromaSubsamplingX, 1)
        XCTAssertEqual(hdrInfo.chromaSubsamplingY, 1)
        XCTAssertEqual(hdrInfo.chromaSamplePosition, 2)

        let format = hdr10Obu.withUnsafeBytes { SpsVuiValidator.makeAv1FormatDescription(from: $0) }
        XCTAssertNotNil(format)

        // Profile 1, 8-bit 4:4:4 (high_bitdepth=0, subsampling 0/0)
        let yuv444Obu = buildAv1SequenceHeaderObu(Av1TestConfig(
            profile: 1,
            width: 2560,
            height: 1440,
            highBitdepth: false,
            monochrome: false,
            primaries: 1,
            transfer: 1,
            matrix: 1,
            chromaSamplePos: 0
        ))
        let info444 = try XCTUnwrap(yuv444Obu.withUnsafeBytes { SpsVuiValidator.parseAv1SequenceHeader(from: $0) })
        XCTAssertEqual(info444.seqProfile, 1)
        XCTAssertFalse(info444.highBitdepth)
        XCTAssertEqual(info444.chromaSubsamplingX, 0)
        XCTAssertEqual(info444.chromaSubsamplingY, 0)
    }

    // MARK: - P1-5: 5.1 & 7.1 RFC 7845 OpusHead magic cookie + AudioToolbox surround decode

    func testScreenOpusDecoderSurround51And71OpusHeadAndMultistreamDecode() throws {
        let head51 = ScreenOpusDecoder.opusHeadMagicCookie(channels: 6)
        XCTAssertEqual(head51.count, 27) // 18B base + 1B family + 2B stream counts + 6B mapping
        XCTAssertEqual(Array(head51.prefix(8)), Array("OpusHead".utf8))
        XCTAssertEqual(head51[9], 6)
        XCTAssertEqual(Array(head51[18...]), [1, 4, 2, 0, 4, 1, 2, 3, 5])

        let head71 = ScreenOpusDecoder.opusHeadMagicCookie(channels: 8)
        XCTAssertEqual(head71.count, 29)
        XCTAssertEqual(head71[9], 8)
        XCTAssertEqual(Array(head71[18...]), [1, 5, 3, 0, 6, 1, 2, 3, 4, 5, 7])

        let dec51 = try XCTUnwrap(ScreenOpusDecoder(channels: 6))
        XCTAssertEqual(dec51.channelCount, 6)
        XCTAssertEqual(dec51.windowSamples, 240 * 6)

        let dec71 = try XCTUnwrap(ScreenOpusDecoder(channels: 8))
        XCTAssertEqual(dec71.channelCount, 8)
        XCTAssertEqual(dec71.windowSamples, 240 * 8)

        // ERR-WIRE-02: AUDIO_FLAG_PCM16 is RFC 7845 Vorbis order [FL, FC, FR, RL, RR, LFE],
        // remapped into CoreAudio MPEG_5_1_A [FL, FR, FC, LFE, RL, RR].
        var pcm16 = Data(count: 240 * 6 * 2)
        pcm16.withUnsafeMutableBytes { raw in
            let ptr = raw.bindMemory(to: Int16.self)
            ptr[1] = 16384 // Vorbis index 1 = Front Center -> CoreAudio index 2
            ptr[2] = 8192 // Vorbis index 2 = Front Right -> CoreAudio index 1
        }
        let decoded = dec51.decode(pcm16, isPcm16: true)
        XCTAssertEqual(decoded.count, 240 * 6)
        XCTAssertEqual(decoded[2], 0.5, accuracy: 0.001, "Vorbis FC must map to MPEG_5_1_A index 2")
        XCTAssertEqual(decoded[1], 0.25, accuracy: 0.001, "Vorbis FR must map to MPEG_5_1_A index 1")

        // Real AudioToolbox 5.1 (4 streams: 2 stereo + 2 mono) & 7.1 (5 streams: 3 stereo + 2 mono)
        // RFC 7845 multistream 5 ms CELT FB packets (TOC 0xEC = stereo 5ms, 0xE8 = mono 5ms).
        // Packet 1 primes the 120-sample CELT lookahead; packet 2 yields full 240-frame windows.
        let packet51 = Data([0xEC, 0x00, 0xEC, 0x00, 0xE8, 0x00, 0xE8])
        var decoded51Count = 0
        dec51.decode(packet51, isPcm16: false) { _ in }
        dec51.decode(packet51, isPcm16: false) { buf in decoded51Count = buf.count }
        XCTAssertEqual(decoded51Count, 240 * 6)

        let packet71 = Data([0xEC, 0x00, 0xEC, 0x00, 0xEC, 0x00, 0xE8, 0x00, 0xE8])
        var decoded71Count = 0
        dec71.decode(packet71, isPcm16: false) { _ in }
        dec71.decode(packet71, isPcm16: false) { buf in decoded71Count = buf.count }
        XCTAssertEqual(decoded71Count, 240 * 8)

        XCTAssertEqual(dec51.magicCookieStatus, noErr, "5.1 OpusHead magic cookie must be accepted")
        XCTAssertEqual(dec71.magicCookieStatus, noErr, "7.1 OpusHead magic cookie must be accepted")
        XCTAssertEqual(dec51.outputLayoutStatus, noErr, "5.1 MPEG_5_1_A output layout must be accepted")
        XCTAssertEqual(dec71.outputLayoutStatus, noErr, "7.1 MPEG_7_1_C output layout must be accepted")
        XCTAssertEqual(dec51.lastDecodeStatus, noErr, "5.1 multistream decode must return noErr")
        XCTAssertEqual(dec71.lastDecodeStatus, noErr, "7.1 multistream decode must return noErr")
    }

    func testScreenOpusMultistreamBankFallbackDecodes51And71AndSelfDelimitedFrames() throws {
        let packet51 = Data([0xEC, 0x00, 0xEC, 0x00, 0xE8, 0x00, 0xE8])
        let bank51 = try XCTUnwrap(ScreenOpusDecoder(channels: 6, forceMultistreamBank: true))
        XCTAssertTrue(bank51.usesMultistreamBank)
        var bank51Count = 0
        bank51.decode(packet51, isPcm16: false) { _ in }
        bank51.decode(packet51, isPcm16: false) { buf in bank51Count = buf.count }
        XCTAssertEqual(bank51Count, 240 * 6)
        XCTAssertEqual(bank51.lastDecodeStatus, noErr)

        let packet71 = Data([0xEC, 0x00, 0xEC, 0x00, 0xEC, 0x00, 0xE8, 0x00, 0xE8])
        let bank71 = try XCTUnwrap(ScreenOpusDecoder(channels: 8, forceMultistreamBank: true))
        XCTAssertTrue(bank71.usesMultistreamBank)
        var bank71Count = 0
        bank71.decode(packet71, isPcm16: false) { _ in }
        bank71.decode(packet71, isPcm16: false) { buf in bank71Count = buf.count }
        XCTAssertEqual(bank71Count, 240 * 8)
        XCTAssertEqual(bank71.lastDecodeStatus, noErr)

        // Verify RFC 6716 Appendix B self-delimited frame extraction (code 0 payload stripping).
        let framed: [UInt8] = [0xEC, 0x03, 0xAA, 0xBB, 0xCC, 0xE8]
        var scratch = [UInt8](repeating: 0, count: 64)
        var offset = 0
        let extractedLen = framed.withUnsafeBytes { raw in
            ScreenOpusMultistreamBank.extractSelfDelimitedPacket(raw, offset: &offset, into: &scratch)
        }
        XCTAssertEqual(extractedLen, 4)
        XCTAssertEqual(Array(scratch.prefix(4)), [0xEC, 0xAA, 0xBB, 0xCC])
        XCTAssertEqual(offset, 5)
    }

    // MARK: - P1-6: Multi-button mouse hold preserves active buttons & ClientRef is lock-free

    @MainActor
    func testPlayInputRouterMultiButtonHoldPreservesOtherHeldButtons() {
        let router = PlayInputRouter()
        let sink = MultiButtonRecordingSink()
        router.attach(sink: sink, swapCommandControl: false)

        // Hold RMB (button 3 -> .right), click LMB (button 1 -> .left) down & up.
        router.handleMouseButton(button: 3, down: true)
        router.handleMouseButton(button: 1, down: true)
        router.handleScroll(vertical: 120, horizontal: 0)
        router.handleMouseButton(button: 1, down: false)
        router.releaseAllKeys()

        XCTAssertEqual(sink.buttonHistory.count, 4)
        XCTAssertEqual(sink.buttonHistory[0].active, [.right])
        XCTAssertEqual(sink.buttonHistory[1].active, [.right, .left])
        XCTAssertEqual(sink.scrollHistory.first?.active, [.right, .left])
        XCTAssertEqual(sink.buttonHistory[2].active, [.right], "Releasing LMB must keep RMB held")
        XCTAssertEqual(sink.buttonHistory[3].active, [], "releaseAllKeys must clear remaining held button")
    }

    func testClientRefIsWaitFreeReadAndWrite() {
        let ref = ClientRef()
        XCTAssertNil(ref.get())
        ref.set(nil)
        XCTAssertNil(ref.get())
    }

    // MARK: - P2: UTF-8 scalar-boundary clipboard splitting

    func testMoonlightClipboardSplitsOnUtf8ScalarBoundariesWithoutDroppingChars() {
        let original = "Hello 🌍🚀🔥 日本語テスト café naïve — 1234567890 🎉🎊✨"
        let chunks = MoonlightPlayInputSink.splitUtf8Chunks(original, maxBytes: MoonlightProtocol.maxUtf8TextBytes)
        XCTAssertGreaterThan(chunks.count, 1)
        for chunk in chunks {
            XCTAssertLessThanOrEqual(chunk.utf8.count, MoonlightProtocol.maxUtf8TextBytes)
            XCTAssertFalse(chunk.isEmpty)
        }
        XCTAssertEqual(chunks.joined(), original, "Rejoined UTF-8 chunks must equal original string without loss")
    }

    // MARK: - Bitstream Test Builders
}

private extension AdversarialAuditP1RegressionTests {
    func buildTestH264Sps(
        vuiPresent: Bool,
        includeColorAndTiming: Bool,
        restrictionPresent: Bool,
        maxReorder: UInt32
    ) -> [UInt8] {
        var writer = RbspBitWriter()
        writeTestH264SpsBaseHeader(into: &writer)
        writer.writeBit(vuiPresent ? 1 : 0)
        if vuiPresent {
            writeTestH264Vui(
                into: &writer,
                includeColorAndTiming: includeColorAndTiming,
                restrictionPresent: restrictionPresent,
                maxReorder: maxReorder
            )
        }
        return [0x67] + SpsVuiValidator.rbspToNal(writer.finishRbspTrailingBits())
    }

    func writeTestH264SpsBaseHeader(into writer: inout RbspBitWriter) {
        writer.writeBits(100, count: 8) // High Profile
        writer.writeBits(0, count: 8) // constraint flags
        writer.writeBits(41, count: 8) // level 4.1
        writer.writeUE(0) // seq_parameter_set_id
        writer.writeUE(1) // chroma_format_idc = 4:2:0
        writer.writeUE(0) // bit_depth_luma_minus8
        writer.writeUE(0) // bit_depth_chroma_minus8
        writer.writeBit(0) // qpprime_y_zero_transform_bypass_flag
        writer.writeBit(0) // seq_scaling_matrix_present_flag
        writer.writeUE(0) // log2_max_frame_num_minus4
        writer.writeUE(0) // pic_order_cnt_type
        writer.writeUE(0) // log2_max_pic_order_cnt_lsb_minus4
        writer.writeUE(1) // max_num_ref_frames = 1
        writer.writeBit(0) // gaps_in_frame_num_value_allowed_flag
        writer.writeUE(119) // pic_width_in_mbs_minus1 (1920)
        writer.writeUE(67) // pic_height_in_map_units_minus1 (1088)
        writer.writeBit(1) // frame_mbs_only_flag
        writer.writeBit(1) // direct_8x8_inference_flag
        writer.writeBit(0) // frame_cropping_flag
    }

    func writeTestH264Vui(
        into writer: inout RbspBitWriter,
        includeColorAndTiming: Bool,
        restrictionPresent: Bool,
        maxReorder: UInt32
    ) {
        writer.writeBit(0) // aspect_ratio_info_present_flag
        writer.writeBit(0) // overscan_info_present_flag
        if includeColorAndTiming {
            writer.writeBit(1) // video_signal_type_present_flag
            writer.writeBits(5, count: 3)
            writer.writeBit(0)
            writer.writeBit(1) // colour_description_present_flag
            writer.writeBits(1, count: 8) // BT.709 primaries
            writer.writeBits(1, count: 8) // BT.709 transfer
            writer.writeBits(1, count: 8) // BT.709 matrix
            writer.writeBit(0) // chroma_loc_info_present_flag
            writer.writeBit(1) // timing_info_present_flag
            writer.writeBits(1, count: 32) // num_units_in_tick
            writer.writeBits(120, count: 32) // time_scale
            writer.writeBit(1) // fixed_frame_rate_flag
        } else {
            writer.writeBits(0, count: 3)
        }
        writer.writeBits(0, count: 3) // nal_hrd + vcl_hrd + pic_struct
        writer.writeBit(restrictionPresent ? 1 : 0)
        if restrictionPresent {
            writer.writeBit(1)
            writer.writeUE(0)
            writer.writeUE(0)
            writer.writeUE(16)
            writer.writeUE(16)
            writer.writeUE(maxReorder)
            writer.writeUE(max(1, maxReorder))
        }
    }

    struct ParsedVuiTail {
        let vuiPresent: UInt32
        let colorPrimaries: UInt32
        let transferCharacteristics: UInt32
        let matrixCoefficients: UInt32
        let numUnitsInTick: UInt32
        let timeScale: UInt32
        let restrictionPresent: UInt32
        let maxNumReorderFrames: UInt32
        let maxDecFrameBuffering: UInt32
    }

    func parseTestH264VuiTail(_ spsNal: [UInt8]) -> ParsedVuiTail? {
        let rbsp = SpsVuiValidator.nalToRbsp(Array(spsNal.dropFirst()))
        var reader = RbspBitReader(bytes: rbsp)
        guard reader.readBits(24) != nil, reader.readUE() != nil,
              reader.readUE() != nil, reader.readUE() != nil, reader.readUE() != nil,
              reader.readBits(2) != nil, reader.readUE() != nil, reader.readUE() != nil,
              reader.readUE() != nil, reader.readUE() != nil, reader.readBit() != nil,
              reader.readUE() != nil, reader.readUE() != nil, reader.readBits(3) != nil,
              let vuiPresent = reader.readBit(), vuiPresent == 1,
              reader.readBit() == 0, reader.readBit() == 0,
              reader.readBit() == 1, reader.readBits(4) != nil, reader.readBit() == 1,
              let primaries = reader.readBits(8),
              let transfer = reader.readBits(8),
              let matrix = reader.readBits(8),
              reader.readBit() == 0, reader.readBit() == 1,
              let numUnits = reader.readBits(32),
              let timeScale = reader.readBits(32),
              reader.readBit() != nil,
              reader.readBits(3) != nil,
              let restriction = reader.readBit(), restriction == 1,
              reader.readBit() != nil,
              reader.readUE() != nil, reader.readUE() != nil,
              reader.readUE() != nil, reader.readUE() != nil,
              let maxReorder = reader.readUE(),
              let maxDecBuf = reader.readUE() else { return nil }
        return ParsedVuiTail(
            vuiPresent: vuiPresent,
            colorPrimaries: primaries,
            transferCharacteristics: transfer,
            matrixCoefficients: matrix,
            numUnitsInTick: numUnits,
            timeScale: timeScale,
            restrictionPresent: restriction,
            maxNumReorderFrames: maxReorder,
            maxDecFrameBuffering: maxDecBuf
        )
    }

    struct Av1TestConfig {
        let profile: UInt32
        let width: UInt32
        let height: UInt32
        let highBitdepth: Bool
        let monochrome: Bool
        let primaries: UInt32
        let transfer: UInt32
        let matrix: UInt32
        let chromaSamplePos: UInt32
    }

    func buildAv1SequenceHeaderObu(_ cfg: Av1TestConfig) -> [UInt8] {
        var writer = RbspBitWriter()
        writer.writeBits(cfg.profile, count: 3)
        writer.writeBit(0) // still_picture
        writer.writeBit(1) // reduced_still_picture_header = 1
        writer.writeBits(13, count: 5) // seq_level_idx[0]
        writer.writeBits(11, count: 4) // frame_width_bits_minus_1 = 11 (12 bits)
        writer.writeBits(11, count: 4) // frame_height_bits_minus_1 = 11 (12 bits)
        writer.writeBits(cfg.width - 1, count: 12)
        writer.writeBits(cfg.height - 1, count: 12)
        writer.writeBits(0, count: 3) // use_128x128 + filter_intra + intra_edge_filter
        writer.writeBits(0, count: 3) // superres + cdef + restoration
        writer.writeBit(cfg.highBitdepth ? 1 : 0)
        if cfg.profile != 1 {
            writer.writeBit(cfg.monochrome ? 1 : 0)
        }
        writer.writeBit(1) // color_description_present_flag
        writer.writeBits(cfg.primaries, count: 8)
        writer.writeBits(cfg.transfer, count: 8)
        writer.writeBits(cfg.matrix, count: 8)
        writer.writeBit(0) // color_range = studio
        if cfg.profile == 0 {
            writer.writeBits(cfg.chromaSamplePos, count: 2)
        }
        writer.writeBit(0) // separate_uv_delta_q
        writer.writeBit(0) // film_grain_params_present
        let payload = writer.finishRbspTrailingBits()
        return [0x0A, UInt8(payload.count)] + payload
    }
}
