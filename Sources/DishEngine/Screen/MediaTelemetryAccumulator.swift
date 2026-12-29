// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.
//
// Inline value struct performing zero-lock, zero-allocation frame
// rate, received bitrate, frame-gap loss, packet-loss PPM, and RFC-3550-style
// inter-arrival jitter EWMA calculations on `ThreadRole.mediaReceive`.

/// Pure inline sliding-window accumulator owned by value inside `ScreenMediaSession`.
struct MediaTelemetryAccumulator: Sendable {
    var fpsWindowStartUs: UInt64 = 0
    var fpsWindowFrames = 0
    var bitrateWindowStartUs: UInt64 = 0
    var bitrateWindowBytes: UInt64 = 0
    var lossWindowStartUs: UInt64 = 0
    var lossWindowShownFrames: UInt64 = 0
    var lossWindowLostFrames: UInt64 = 0
    var lastDecodedFrameNumber: UInt32 = 0
    var rateWindowStartUs: UInt64 = 0
    var rateWindowBytes: UInt64 = 0
    var lossWindowStartHighest: UInt64 = 0
    var lossWindowStartReceived: UInt64 = 0
    var hasLastVideoJitterSample = false
    var lastVideoArrivalUs: UInt64 = 0
    var lastVideoSendTimeUs: UInt32 = 0
    var jitterEwma16: Int64 = 0

    mutating func resetVideoMetrics() {
        fpsWindowStartUs = 0
        fpsWindowFrames = 0
        lossWindowStartUs = 0
        lossWindowShownFrames = 0
        lossWindowLostFrames = 0
        lastDecodedFrameNumber = 0
        hasLastVideoJitterSample = false
        jitterEwma16 = 0
    }

    mutating func recordFrameRate(nowUs: UInt64) -> Int? {
        if fpsWindowStartUs == 0 {
            fpsWindowStartUs = nowUs
        }
        fpsWindowFrames += 1
        let elapsedUs = nowUs &- fpsWindowStartUs
        guard elapsedUs >= 1_000_000 else { return nil }
        let measured = Int((UInt64(fpsWindowFrames) * 1_000_000 + elapsedUs / 2) / elapsedUs)
        fpsWindowStartUs = nowUs
        fpsWindowFrames = 0
        return measured
    }

    mutating func recordReceivedBitrate(bytes: Int, nowUs: UInt64) -> UInt64? {
        if bitrateWindowStartUs == 0 {
            bitrateWindowStartUs = nowUs
        }
        bitrateWindowBytes &+= UInt64(max(0, bytes))
        let elapsedUs = nowUs &- bitrateWindowStartUs
        guard elapsedUs >= 500_000 else { return nil }
        let bits = bitrateWindowBytes &* 8
        let bps = (bits &* 1_000_000) / elapsedUs
        bitrateWindowStartUs = nowUs
        bitrateWindowBytes = 0
        return bps
    }

    mutating func recordFrameLoss(frameNumber: UInt32, nowUs: UInt64) -> Int64? {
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
        let tenths: Int64? = if total > 0 {
            Int64(min((lossWindowLostFrames &* 1000 &+ total / 2) / total, 1000))
        } else {
            nil
        }
        if (nowUs &- lossWindowStartUs) >= 2_000_000 {
            lossWindowStartUs = nowUs
            lossWindowShownFrames = 0
            lossWindowLostFrames = 0
        }
        return tenths
    }

    mutating func recordRateAndLoss(
        datagramBytes: Int,
        nowUs: UInt64,
        highestPacket: UInt64,
        receivedPackets: UInt64
    ) -> (bitrateBps: Int, lossPerMillion: Int?)? {
        if rateWindowStartUs == 0 {
            rateWindowStartUs = nowUs
            lossWindowStartHighest = highestPacket
            lossWindowStartReceived = receivedPackets
        }
        rateWindowBytes &+= UInt64(max(0, datagramBytes))
        let elapsedUs = nowUs &- rateWindowStartUs
        guard elapsedUs >= 1_000_000 else { return nil }
        let bits = rateWindowBytes.multipliedReportingOverflow(by: 8).partialValue
        let bps = Int(min(bits * 1_000_000 / elapsedUs, UInt64(Int.max)))
        let deltaHighest = highestPacket >= lossWindowStartHighest
            ? (highestPacket &- lossWindowStartHighest)
            : 0
        let deltaReceived = receivedPackets >= lossWindowStartReceived
            ? (receivedPackets &- lossWindowStartReceived)
            : 0
        let lossPpm: Int? = if deltaHighest > 0 {
            Int(min(((deltaHighest > deltaReceived ? (deltaHighest &- deltaReceived) : 0) * 1_000_000) / deltaHighest, 1_000_000))
        } else if deltaReceived > 0 {
            0
        } else {
            nil
        }
        rateWindowStartUs = nowUs
        rateWindowBytes = 0
        lossWindowStartHighest = highestPacket
        lossWindowStartReceived = receivedPackets
        return (bps, lossPpm)
    }

    mutating func recordVideoJitter(sendTimeUs: UInt32, arrivalUs: UInt64) -> Int? {
        defer {
            lastVideoSendTimeUs = sendTimeUs
            lastVideoArrivalUs = arrivalUs
            hasLastVideoJitterSample = true
        }
        guard hasLastVideoJitterSample, arrivalUs >= lastVideoArrivalUs else { return nil }
        let sendDelta = Int64(Int32(bitPattern: sendTimeUs &- lastVideoSendTimeUs))
        let arrivalDelta = Int64(min(arrivalUs &- lastVideoArrivalUs, UInt64(Int64.max)))
        let diff = abs(arrivalDelta - sendDelta)
        jitterEwma16 += diff - (jitterEwma16 >> 4)
        return Int(max(0, jitterEwma16 >> 4))
    }
}
