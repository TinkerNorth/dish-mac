// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import XCTest
@testable import DishEngine

/// Deterministic sub-millisecond unit tests for `MediaTelemetryAccumulator` and
/// `MediaWireState` inline value structs extracted from `ScreenMediaSession`.
final class MediaTelemetryAccumulatorTests: XCTestCase {

    func testFrameRateWindowEmitsAfterOneSecondAndResets() {
        var acc = MediaTelemetryAccumulator()
        for idx in 0 ..< 59 {
            XCTAssertNil(acc.recordFrameRate(nowUs: 1_000_000 + UInt64(idx) * 16_667))
        }
        let fps = acc.recordFrameRate(nowUs: 2_000_000)
        XCTAssertEqual(fps, 60)
        XCTAssertEqual(acc.fpsWindowFrames, 0)
    }

    func testReceivedBitrateEmitsAfterHalfSecondWindow() {
        var acc = MediaTelemetryAccumulator()
        XCTAssertNil(acc.recordReceivedBitrate(bytes: 500_000, nowUs: 1_000_000))
        let bps = acc.recordReceivedBitrate(bytes: 500_000, nowUs: 1_500_000)
        // 1,000,000 bytes in 0.5 s = 16,000,000 bps.
        XCTAssertEqual(bps, 16_000_000)
    }

    func testFrameLossTracksMissingFrameGapsAndResetsAfterTwoSeconds() {
        var acc = MediaTelemetryAccumulator()
        XCTAssertEqual(acc.recordFrameLoss(frameNumber: 1, nowUs: 1_000_000), 0)
        // Frame 3 skips frame 2 -> 1 lost out of 3 total -> 333 tenths of a percent (33.3%).
        XCTAssertEqual(acc.recordFrameLoss(frameNumber: 3, nowUs: 1_100_000), 333)
        // After 2 s window resets shown/lost counters.
        _ = acc.recordFrameLoss(frameNumber: 4, nowUs: 3_200_000)
        XCTAssertEqual(acc.lossWindowShownFrames, 0)
        XCTAssertEqual(acc.lossWindowLostFrames, 0)
    }

    func testRateAndLossComputesBitrateAndPartsPerMillion() throws {
        var acc = MediaTelemetryAccumulator()
        XCTAssertNil(acc.recordRateAndLoss(datagramBytes: 125_000, nowUs: 1_000_000, highestPacket: 100, receivedPackets: 100))
        let sample = try XCTUnwrap(
            acc.recordRateAndLoss(datagramBytes: 125_000, nowUs: 2_000_000, highestPacket: 200, receivedPackets: 195)
        )
        XCTAssertEqual(sample.bitrateBps, 2_000_000)
        // 5 lost out of 100 packets = 50,000 ppm (5%).
        XCTAssertEqual(sample.lossPerMillion, 50_000)
    }

    func testVideoJitterEwmaConvergesAndResetClearsVideoState() throws {
        var acc = MediaTelemetryAccumulator()
        XCTAssertNil(acc.recordVideoJitter(sendTimeUs: 10_000, arrivalUs: 10_000))
        // 0 jitter when arrival delta matches send delta.
        XCTAssertEqual(acc.recordVideoJitter(sendTimeUs: 26_667, arrivalUs: 26_667), 0)
        // +1600 us arrival burst -> ewma16 adds 1600 -> jitter >> 4 = 100 us.
        let jitter = try XCTUnwrap(acc.recordVideoJitter(sendTimeUs: 43_334, arrivalUs: 44_934))
        XCTAssertEqual(jitter, 100)

        acc.resetVideoMetrics()
        XCTAssertFalse(acc.hasLastVideoJitterSample)
        XCTAssertEqual(acc.jitterEwma16, 0)
        XCTAssertEqual(acc.lastDecodedFrameNumber, 0)
    }

    func testMediaWireStatePingEchoAndStallCadence() {
        var wire = MediaWireState(createdAtUs: 1_000_000, video: nil, audioActive: true, audioChannels: 2)
        XCTAssertEqual(wire.nextPacketNumber(), 0)
        XCTAssertEqual(wire.nextPacketNumber(), 1)

        // Nothing to echo sentinel before first packet.
        XCTAssertEqual(wire.currentEchoFields(nowUs: 1_050_000).holdUs, ScreenMediaConstants.nothingToEchoHoldUs)
        wire.noteEcho(sendTimeUs: 4200, nowUs: 1_050_000, streamNowUs: 50_000)
        let echo = wire.currentEchoFields(nowUs: 1_050_300)
        XCTAssertEqual(echo.sendTimeUs, 4200)
        XCTAssertEqual(echo.arrivalUs, 50_000)
        XCTAssertEqual(echo.holdUs, 300)

        // Opening ping fires immediately, throttled until openingPingIntervalMs.
        XCTAssertEqual(wire.pollPingSeq(nowUs: 1_050_000), 1)
        XCTAssertNil(wire.pollPingSeq(nowUs: 1_060_000))
        let openingGapUs = UInt64(ScreenMediaConstants.openingPingIntervalMs) * 1000
        XCTAssertEqual(wire.pollPingSeq(nowUs: 1_050_000 + openingGapUs), 2)

        // Link stall notice at 1 s and REST refresh at 5 s.
        wire.noteDatagramAccepted(nowUs: 2_000_000)
        let healthy = wire.evaluateLinkStall(nowUs: 2_500_000)
        XCTAssertFalse(healthy.isStalled)
        XCTAssertFalse(healthy.needsRestRefresh)

        let stalled = wire.evaluateLinkStall(nowUs: 2_000_000 + ScreenMediaConstants.streamStallNoticeUs)
        XCTAssertTrue(stalled.isStalled)
        XCTAssertFalse(stalled.needsRestRefresh)

        let refresh = wire.evaluateLinkStall(nowUs: 2_000_000 + ScreenMediaConstants.streamStallRefreshUs)
        XCTAssertTrue(refresh.isStalled)
        XCTAssertTrue(refresh.needsRestRefresh)
        // Second check immediately after does not re-trigger REST refresh.
        XCTAssertFalse(wire.evaluateLinkStall(nowUs: 2_000_000 + ScreenMediaConstants.streamStallRefreshUs + 1000).needsRestRefresh)
    }
}
