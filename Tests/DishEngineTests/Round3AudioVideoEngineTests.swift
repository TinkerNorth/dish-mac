// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.
//
// Red-first engine tests for Round-3 audio, video, and input invariants:
// HEVC zero-reorder SPS patching preserving HDR10 VUI bytes, preferred-layout
// channel probing, HAL buffer save/restore, AirPods->USB DAC route retention,
// Moonlight RS(6,4) dynamic baseSequence + UInt16 wrap, cold FrameSlabPool trim,
// zero-underrun C POD local mute, and multi-pad DesktopVirtualMouseDriver scan.

import CoreAudio
import DishAtomics
import DishCore
import Foundation
import XCTest
@testable import DishEngine

private final class StubDesktopMouseSink: PlayInputSink, @unchecked Sendable {
    let relCount = AtomicCounter()
    func sendKeyboard(_: KeyboardPacket) {}
    func sendText(_: String) {}
    func sendPointerAbs(_: PointerAbsPacket) {}
    func sendPointerRel(_: PointerRelPacket) {
        relCount.increment()
    }

    func sendScroll(vertical _: Int16, horizontal _: Int16, activeButtons _: PointerButtonMask) {}
    func sendMouseButton(down _: Bool, button _: UInt8, activeButtons _: PointerButtonMask) {}
    func sendSessionMode(_: ScreenSessionMode) {}
    func sendClipboardText(_: String) {}
}

final class Round3AudioVideoEngineTests: XCTestCase {

    // MARK: - HEVC SPS zero-reorder patcher preserving HDR10 VUI (APP-EDGE-21)

    func testHevcZeroReorderPatchesNonZeroReorderWhilePreservingTrailingHdr10VuiBits() throws {
        let trailingSentinel: [UInt32] = [0xA5, 0x5A, 0x09, 0x10, 0x09] // simulates BT.2020/PQ VUI payload
        let spsWithReorder = buildMinimalHevcSps(maxReorder: 2, maxLatency: 3, trailingBytes: trailingSentinel)
        let patched = SpsVuiValidator.ensureHevcZeroReorder(spsWithReorder)
        XCTAssertNotEqual(patched, spsWithReorder, "HEVC SPS with max_num_reorder_pics == 2 must be patched")

        let parsed = try XCTUnwrap(parseMinimalHevcSps(patched, trailingCount: trailingSentinel.count))
        XCTAssertEqual(parsed.maxDecPicBufferingMinus1, 2)
        XCTAssertEqual(parsed.maxNumReorderPics, 0, "patched HEVC SPS must declare 0 reorder frames")
        XCTAssertEqual(parsed.maxLatencyIncreasePlus1, 0)
        XCTAssertEqual(parsed.trailingBytes, trailingSentinel, "trailing HDR10 VUI payload must be preserved bit-for-bit")

        // Already-zero SPS returns byte-for-byte unchanged.
        XCTAssertEqual(SpsVuiValidator.ensureHevcZeroReorder(patched), patched)
    }

    // MARK: - CoreAudio HAL probing, buffer save/restore, and route monitor

    func testResolveOutputChannelsPrefersLayoutAndNeverSumsMultiStreamInterfaces() {
        XCTAssertEqual(ScreenAudioOutputUnit.resolveOutputChannels(preferredLayoutChannels: 6, streamChannelCounts: [2, 2, 2, 2]), 6)
        XCTAssertEqual(ScreenAudioOutputUnit.resolveOutputChannels(preferredLayoutChannels: 8, streamChannelCounts: [2]), 8)
        // Multi-stream USB interface exposing four stereo streams [2, 2, 2, 2] must NOT sum to 8!
        XCTAssertEqual(ScreenAudioOutputUnit.resolveOutputChannels(preferredLayoutChannels: nil, streamChannelCounts: [2, 2, 2, 2]), 2)
        XCTAssertEqual(ScreenAudioOutputUnit.resolveOutputChannels(preferredLayoutChannels: nil, streamChannelCounts: [6, 2]), 6)
        XCTAssertEqual(ScreenAudioOutputUnit.resolveOutputChannels(preferredLayoutChannels: nil, streamChannelCounts: []), 2)
    }

    func testHalBufferRestoreTargetRestoresOnlyWhenStillAtDishValue() {
        XCTAssertEqual(ScreenAudioOutputUnit.bufferRestoreTarget(original: 512, applied: 240, current: 240), 512)
        XCTAssertNil(ScreenAudioOutputUnit.bufferRestoreTarget(original: 512, applied: 240, current: 1024))
        XCTAssertNil(ScreenAudioOutputUnit.bufferRestoreTarget(original: 240, applied: 240, current: 240))
        XCTAssertNil(ScreenAudioOutputUnit.bufferRestoreTarget(original: nil, applied: 240, current: 240))
    }

    func testExternalToExternalOutputSwitchKeepsPcSoundAlive() {
        // AirPods -> USB DAC (both external) must NOT silence PC sound (APP-EDGE-15).
        XCTAssertFalse(
            ScreenOutputRouteMonitor.shouldStopOnDefaultDeviceChange(
                previousChanged: true,
                previousWasExternal: true,
                previousWasDisplay: false,
                previousAlive: false,
                hasNextDevice: true,
                nextIsExternal: true,
                nextIsDisplay: false
            )
        )
        // Headphones -> HDMI AVR must NOT silence PC sound.
        XCTAssertFalse(
            ScreenOutputRouteMonitor.shouldStopOnDefaultDeviceChange(
                previousChanged: true,
                previousWasExternal: true,
                previousWasDisplay: false,
                previousAlive: false,
                hasNextDevice: true,
                nextIsExternal: false,
                nextIsDisplay: true
            )
        )
        // AirPods -> Built-in Speakers DOES stop PC sound for privacy.
        XCTAssertTrue(
            ScreenOutputRouteMonitor.shouldStopOnDefaultDeviceChange(
                previousChanged: true,
                previousWasExternal: true,
                previousWasDisplay: false,
                previousAlive: false,
                hasNextDevice: true,
                nextIsExternal: false,
                nextIsDisplay: false
            )
        )
    }

    // MARK: - Moonlight RS(6,4) dynamic baseSequence + UInt16 wraparound (APP-EDGE-13)

    func testAudioFecBlockRecoversAcrossNonZeroModuloAndUInt16Wraparound() {
        let shardSize = 64
        for baseSeq in [UInt16(101), UInt16(102), UInt16(103), UInt16(65534)] {
            let shards = (0 ..< 4).map { idx in
                (0 ..< shardSize).map { UInt8(truncatingIfNeeded: Int(baseSeq) &+ idx &* 31 &+ $0 &* 13) }
            }
            let parities = encodeVandermondeAudioParities(shards: shards, parityCount: 2, shardSize: shardSize)
            let fec = AudioFecBlock()
            // Deliver shards 0 and 3 BEFORE parity anchors the block (simulating dynamic baseSequence).
            shards[0].withUnsafeBytes { fec.recordDataPacket(seq: baseSeq, bytes: $0) }
            shards[3].withUnsafeBytes { fec.recordDataPacket(seq: baseSeq &+ 3, bytes: $0) }
            fec.anchorToParityBase(baseSeq)
            parities[0].withUnsafeBytes { fec.storeParity(shardIndex: 0, bytes: $0) }
            parities[1].withUnsafeBytes { fec.storeParity(shardIndex: 1, bytes: $0) }

            var recovered: [UInt16: [UInt8]] = [:]
            fec.recoverMissing { seq, raw in
                recovered[seq] = Array(raw.bindMemory(to: UInt8.self))
            }
            XCTAssertEqual(recovered[baseSeq &+ 1], shards[1], "failed recovery for baseSeq=\(baseSeq) shard 1")
            XCTAssertEqual(recovered[baseSeq &+ 2], shards[2], "failed recovery for baseSeq=\(baseSeq) shard 2")
        }
    }

    // MARK: - Cold FrameSlabPool trim, VT submission ring, C POD zero-underrun mute, multi-pad virtual mouse

    func testColdFrameSlabTrimZeroUnderrunMuteAndSubmissionRingCapacity() {
        let pool = FrameSlabPool(preallocate: 2, maxCount: 4, initialCapacity: 4096)
        let slab = pool.checkout(minBytes: 2_000_000)
        XCTAssertGreaterThanOrEqual(slab.capacity, 2_000_000)
        pool.recycle(slab)
        pool.trimOversized(maxBytes: 65536)
        let trimmed = pool.checkout(minBytes: 1024)
        XCTAssertEqual(trimmed.capacity, 65536, "cold trimOversized must reclaim oversized IDR slabs")
        XCTAssertEqual(VideoToolboxDecoder.submissionRingCapacity, 16)

        // C POD local_muted outputs exact silence while draining ring with ZERO underruns!
        let ring = ScreenAudioRing(capacityWindows: 8, channels: 2)
        let tone = [Float](repeating: 0.5, count: 480)
        ring.write(tone)
        ring.write(tone)
        ring.write(tone)
        ring.setLocalMuted(true)
        XCTAssertTrue(ring.isLocalMuted)
        var out = [Float](repeating: 1.0, count: 480)
        out.withUnsafeMutableBufferPointer { buf in
            guard let base = buf.baseAddress else { return }
            ring.read(into: base, count: 480)
        }
        XCTAssertTrue(out.allSatisfy { $0 == 0.0 }, "local_muted must emit exact silence")
        XCTAssertEqual(ring.underruns, 0, "local_muted must never trigger audio underruns")

        let mailbox = ScreenFrameMailbox()
        XCTAssertFalse(mailbox.isRenderPaused)
        mailbox.setRenderPaused(true)
        XCTAssertTrue(mailbox.isRenderPaused)
        mailbox.setRenderPaused(false)
        XCTAssertFalse(mailbox.isRenderPaused)
    }

    func testDesktopVirtualMouseScansPastIdlePadZeroToDeflectedPadOne() {
        let sink = StubDesktopMouseSink()
        let driver = DesktopVirtualMouseDriver()
        defer { driver.stop() }
        let pad0 = PadFeed(deviceId: "pad-0", lastInputMs: AtomicInt(), sent: AtomicCounter())
        let pad1 = PadFeed(deviceId: "pad-1", lastInputMs: AtomicInt(), sent: AtomicCounter())
        pad0.setPlayChordMode(active: true, desktopMode: true, wakeRelay: driver.wakeRelay)
        pad1.setPlayChordMode(active: true, desktopMode: true, wakeRelay: driver.wakeRelay)

        // Pad 0 is neutral; Pad 1 deflects right stick -> DesktopVirtualMouseDriver must move pointer.
        pad0.publishIfChanged(.released)
        var deflected = GamepadReport.released
        deflected.rx = 24000
        pad1.publishIfChanged(deflected)
        driver.configure(active: true, desktopMode: true, sink: sink, feeds: [pad0, pad1])
        driver.wakeRelay.signal()

        let deadline = Date().addingTimeInterval(2.0)
        while sink.relCount.current() == 0, Date() < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.01))
        }
        XCTAssertGreaterThan(sink.relCount.current(), 0, "non-neutral pad 1 must drive desktop mouse even when pad 0 is idle")
    }

    func testStereoStartOnSurroundHardwarePreserves8ChRingAndPayloadHeadroom() {
        XCTAssertEqual(ScreenAudioPacketRing.maxPayloadBytes, 4096, "N-02: must hold 7.1 5 ms PCM16 (3,840 B)")
        let player = ScreenAudioPlayer(
            channels: 2,
            outputFactory: { _ in nil },
            routeMonitor: NoopRound3AudioRouteMonitor(),
            probedHardwareChannels: 8
        )
        defer { player.stop() }
        XCTAssertEqual(player.primaryRing.channels, 8, "B-07: stereo start on 7.1 AVR must not clamp ring to 2ch")
        XCTAssertEqual(player.ring.channels, 8)
        XCTAssertEqual(player.healthSnapshot().outputChannels, 8)
        player.setTargetChannels(6)
        XCTAssertEqual(player.desiredInputChannelsWord.loadRelaxed(), 6)
        player.setTargetChannels(8)
        XCTAssertEqual(player.desiredInputChannelsWord.loadRelaxed(), 8)
    }
}

private final class NoopRound3AudioRouteMonitor: ScreenOutputRouteMonitoring {
    func start(onOutputLost _: @escaping @Sendable () -> Void) {}
    func stop() {}
}

private extension Round3AudioVideoEngineTests {

    func buildMinimalHevcSps(maxReorder: UInt32, maxLatency: UInt32, trailingBytes: [UInt32]) -> [UInt8] {
        var writer = RbspBitWriter()
        writer.writeBits(0, count: 4) // sps_video_parameter_set_id
        writer.writeBits(0, count: 3) // sps_max_sub_layers_minus1 = 0
        writer.writeBit(1) // sps_temporal_id_nesting_flag
        writer.writeBits(0x0160_0000, count: 32) // general_profile + compat
        writer.writeBits(0x0000_0000, count: 32)
        writer.writeBits(0x0000_0078, count: 32) // constraint + level_idc
        writer.writeUE(0) // sps_seq_parameter_set_id
        writer.writeUE(1) // chroma_format_idc = 4:2:0
        writer.writeUE(1920) // pic_width
        writer.writeUE(1080) // pic_height
        writer.writeBit(0) // conformance_window_flag
        writer.writeUE(2) // bit_depth_luma_minus8 (10-bit)
        writer.writeUE(2) // bit_depth_chroma_minus8 (10-bit)
        writer.writeUE(4) // log2_max_pic_order_cnt_lsb_minus4
        writer.writeBit(1) // sps_sub_layer_ordering_info_present_flag
        writer.writeUE(2) // sps_max_dec_pic_buffering_minus1[0]
        writer.writeUE(maxReorder) // sps_max_num_reorder_pics[0]
        writer.writeUE(maxLatency) // sps_max_latency_increase_plus1[0]
        for byte in trailingBytes {
            writer.writeBits(byte, count: 8)
        }
        return [0x42, 0x01] + SpsVuiValidator.rbspToNal(writer.finishRbspTrailingBits())
    }

    struct ParsedHevcOrdering {
        let maxDecPicBufferingMinus1: UInt32
        let maxNumReorderPics: UInt32
        let maxLatencyIncreasePlus1: UInt32
        let trailingBytes: [UInt32]
    }

    func parseMinimalHevcSps(_ nal: [UInt8], trailingCount: Int) -> ParsedHevcOrdering? {
        let rbsp = SpsVuiValidator.nalToRbsp(Array(nal.dropFirst(2)))
        var reader = RbspBitReader(bytes: rbsp)
        guard reader.readBits(4) != nil,
              reader.readBits(3) != nil,
              reader.readBit() != nil,
              reader.readBits(32) != nil,
              reader.readBits(32) != nil,
              reader.readBits(32) != nil,
              reader.readUE() != nil,
              reader.readUE() != nil,
              reader.readUE() != nil,
              reader.readUE() != nil,
              reader.readBit() != nil,
              reader.readUE() != nil,
              reader.readUE() != nil,
              reader.readUE() != nil,
              reader.readBit() == 1,
              let maxDecBuf = reader.readUE(),
              let maxReorder = reader.readUE(),
              let maxLatency = reader.readUE() else { return nil }
        var tail: [UInt32] = []
        for _ in 0 ..< trailingCount {
            guard let byte = reader.readBits(8) else { return nil }
            tail.append(byte)
        }
        return ParsedHevcOrdering(
            maxDecPicBufferingMinus1: maxDecBuf,
            maxNumReorderPics: maxReorder,
            maxLatencyIncreasePlus1: maxLatency,
            trailingBytes: tail
        )
    }

    func encodeVandermondeAudioParities(shards: [[UInt8]], parityCount: Int, shardSize: Int) -> [[UInt8]] {
        let dataCopies = shards.map { shard -> UnsafeMutablePointer<UInt8> in
            let ptr = UnsafeMutablePointer<UInt8>.allocate(capacity: shardSize)
            shard.withUnsafeBufferPointer { buf in
                if let base = buf.baseAddress {
                    ptr.update(from: base, count: shardSize)
                }
            }
            return ptr
        }
        defer { dataCopies.forEach { $0.deallocate() } }
        let parityPtrs = (0 ..< parityCount).map { _ in UnsafeMutablePointer<UInt8>.allocate(capacity: shardSize) }
        defer { parityPtrs.forEach { $0.deallocate() } }
        let dataPtrs = dataCopies.map { UnsafePointer<UInt8>($0) }
        let ok = dataPtrs.withUnsafeBufferPointer { dBuf in
            parityPtrs.withUnsafeBufferPointer { pBuf in
                guard let dBase = dBuf.baseAddress, let pBase = pBuf.baseAddress else { return false }
                return dish_rs_encode_parity_vandermonde(UInt32(shards.count), shardSize, dBase, UInt32(parityCount), pBase)
            }
        }
        XCTAssertTrue(ok)
        return parityPtrs.map { Array(UnsafeBufferPointer(start: $0, count: shardSize)) }
    }
}
