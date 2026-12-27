// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.
//
// Zero-lock frame rate, bitrate, loss, and inter-arrival jitter telemetry
// updaters driven exclusively on `ScreenMediaSession`'s `ThreadRole.mediaReceive`
// loop.

import Foundation

extension ScreenMediaSession {

    func recordFrameRate(nowUs: UInt64) {
        if fpsWindowStartUs == 0 {
            fpsWindowStartUs = nowUs
        }
        fpsWindowFrames += 1
        let elapsedUs = nowUs &- fpsWindowStartUs
        if elapsedUs >= 1_000_000 {
            let measured = Int((UInt64(fpsWindowFrames) * 1_000_000 + elapsedUs / 2) / elapsedUs)
            fpsWord.store(Int64(measured))
            telemetryStore.recordFps(measured)
            fpsWindowStartUs = nowUs
            fpsWindowFrames = 0
        }
    }

    func recordReceivedBitrate(bytes: Int, nowUs: UInt64) {
        if bitrateWindowStartUs == 0 {
            bitrateWindowStartUs = nowUs
        }
        bitrateWindowBytes &+= UInt64(max(0, bytes))
        let elapsedUs = nowUs &- bitrateWindowStartUs
        if elapsedUs >= 500_000 {
            let bits = bitrateWindowBytes &* 8
            let bps = (bits &* 1_000_000) / elapsedUs
            bitsPerSecondWord.store(Int64(bitPattern: bps))
            bitrateWindowStartUs = nowUs
            bitrateWindowBytes = 0
        }
    }

    func recordFrameLoss(frameNumber: UInt32, nowUs: UInt64) {
        if lossWindowStartUs == 0 {
            lossWindowStartUs = nowUs
        }
        if lastDecodedFrameNumber > 0, frameNumber > lastDecodedFrameNumber &+ 1 {
            lossWindowLostFrames &+= UInt64(frameNumber &- lastDecodedFrameNumber &- 1)
        }
        if frameNumber > lastDecodedFrameNumber {
            lastDecodedFrameNumber = frameNumber
        }
        lossWindowShownFrames &+= 1
        let total = lossWindowShownFrames &+ lossWindowLostFrames
        if total > 0 {
            let tenths = (lossWindowLostFrames &* 1000 &+ total / 2) / total
            lossTenthsPercentWord.store(Int64(min(tenths, 1000)))
        }
        if (nowUs &- lossWindowStartUs) >= 2_000_000 {
            lossWindowStartUs = nowUs
            lossWindowShownFrames = 0
            lossWindowLostFrames = 0
        }
    }

    func recordRateAndLoss(datagramBytes: Int, nowUs: UInt64) {
        if rateWindowStartUs == 0 {
            rateWindowStartUs = nowUs
            lossWindowStartHighest = replay.highestPacket
            lossWindowStartReceived = replay.receivedPackets
        }
        rateWindowBytes &+= UInt64(max(0, datagramBytes))
        let elapsedUs = nowUs &- rateWindowStartUs
        guard elapsedUs >= 1_000_000 else { return }
        let bits = rateWindowBytes.multipliedReportingOverflow(by: 8).partialValue
        let bps = Int(min(bits * 1_000_000 / elapsedUs, UInt64(Int.max)))
        telemetryStore.recordBitrateBps(bps)
        let deltaHighest = replay.highestPacket >= lossWindowStartHighest
            ? (replay.highestPacket &- lossWindowStartHighest)
            : 0
        let deltaReceived = replay.receivedPackets >= lossWindowStartReceived
            ? (replay.receivedPackets &- lossWindowStartReceived)
            : 0
        if deltaHighest > 0 {
            let lost = deltaHighest > deltaReceived ? (deltaHighest &- deltaReceived) : 0
            let ppm = Int(min((lost * 1_000_000) / deltaHighest, 1_000_000))
            telemetryStore.recordLossPerMillion(ppm)
        } else if deltaReceived > 0 {
            telemetryStore.recordLossPerMillion(0)
        }
        rateWindowStartUs = nowUs
        rateWindowBytes = 0
        lossWindowStartHighest = replay.highestPacket
        lossWindowStartReceived = replay.receivedPackets
    }

    func recordVideoJitter(sendTimeUs: UInt32, arrivalUs: UInt64) {
        defer {
            lastVideoSendTimeUs = sendTimeUs
            lastVideoArrivalUs = arrivalUs
            hasLastVideoJitterSample = true
        }
        guard hasLastVideoJitterSample, arrivalUs >= lastVideoArrivalUs else { return }
        let sendDelta = Int64(Int32(bitPattern: sendTimeUs &- lastVideoSendTimeUs))
        let arrivalDelta = Int64(min(arrivalUs &- lastVideoArrivalUs, UInt64(Int64.max)))
        let diff = abs(arrivalDelta - sendDelta)
        jitterEwma16 += diff - (jitterEwma16 >> 4)
        telemetryStore.recordJitterUs(Int(max(0, jitterEwma16 >> 4)))
    }
}
