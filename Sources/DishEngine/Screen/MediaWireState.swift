// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.
//
// Inline value struct holding `ScreenMediaSession`'s single-thread
// `ThreadRole.mediaReceive` wire cadence, echo timestamps, stall timers, and
// active track descriptors with zero locks and zero heap allocations.

import DishCore

/// Inline value state owned exclusively by `ThreadRole.mediaReceive`.
struct MediaWireState: Sendable {
    let createdAtUs: UInt64
    var currentVideoSpec: ScreenVideoStreamSpec?
    var hasVideoOnLoop: Bool
    var audioActiveOnLoop: Bool
    var audioChannelsOnLoop: Int
    var frameIntervalUs: UInt64
    var sendPacketNumber: UInt64 = 0
    var pingSeq: UInt32 = 0
    var lastPingSentUs: UInt64 = 0
    var lastReportSentUs: UInt64 = 0
    var lastAcceptedDatagramUs: UInt64 = 0
    var lastRestRefreshUs: UInt64 = 0
    var acceptedAnyDatagram = false
    var completedSinceReport = 0
    var lastEchoSendTimeUs: UInt32 = 0
    var lastEchoArrivalUs: UInt32 = 0
    var hasEcho = false
    var lastEchoAtUs: UInt64 = 0
    var lastPipelineUs: UInt16 = 0
    var consecutiveDecodeFailures = 0

    init(
        createdAtUs: UInt64,
        video: ScreenVideoStreamSpec?,
        audioActive: Bool,
        audioChannels: Int
    ) {
        self.createdAtUs = createdAtUs
        currentVideoSpec = video
        hasVideoOnLoop = video != nil
        audioActiveOnLoop = audioActive
        audioChannelsOnLoop = audioChannels
        frameIntervalUs = UInt64(1_000_000 / max(1, video?.fps ?? 60))
    }

    mutating func nextPacketNumber() -> UInt64 {
        let packet = sendPacketNumber
        sendPacketNumber &+= 1
        return packet
    }

    mutating func noteDatagramAccepted(nowUs: UInt64) {
        acceptedAnyDatagram = true
        lastAcceptedDatagramUs = nowUs
    }

    mutating func noteEcho(sendTimeUs: UInt32, nowUs: UInt64, streamNowUs: UInt64) {
        hasEcho = true
        lastEchoSendTimeUs = sendTimeUs
        lastEchoArrivalUs = UInt32(truncatingIfNeeded: streamNowUs)
        lastEchoAtUs = nowUs
    }

    func currentEchoFields(nowUs: UInt64) -> (sendTimeUs: UInt32, arrivalUs: UInt32, holdUs: UInt16) {
        guard hasEcho else { return (0, 0, ScreenMediaConstants.nothingToEchoHoldUs) }
        let delta = nowUs >= lastEchoAtUs ? (nowUs &- lastEchoAtUs) : 0
        return (lastEchoSendTimeUs, lastEchoArrivalUs, UInt16(min(delta, UInt64(UInt16.max))))
    }

    mutating func pollPingSeq(nowUs: UInt64) -> UInt32? {
        let intervalMs = acceptedAnyDatagram
            ? ScreenMediaConstants.steadyPingIntervalMs
            : ScreenMediaConstants.openingPingIntervalMs
        let intervalUs = UInt64(intervalMs) * 1000
        guard lastPingSentUs == 0 || (nowUs &- lastPingSentUs) >= intervalUs else { return nil }
        lastPingSentUs = nowUs
        pingSeq &+= 1
        return pingSeq
    }

    mutating func evaluateLinkStall(nowUs: UInt64) -> (isStalled: Bool, needsRestRefresh: Bool) {
        let reference = acceptedAnyDatagram ? lastAcceptedDatagramUs : createdAtUs
        let silentUs = nowUs &- reference
        let stalled = silentUs >= ScreenMediaConstants.streamStallNoticeUs
        let refreshDue = silentUs >= ScreenMediaConstants.streamStallRefreshUs
            && (lastRestRefreshUs == 0 || (nowUs &- lastRestRefreshUs) >= ScreenMediaConstants.streamStallRefreshUs)
        if refreshDue {
            lastRestRefreshUs = nowUs
        }
        return (stalled, refreshDue)
    }

    mutating func resetVideoCounters() {
        completedSinceReport = 0
        lastPipelineUs = 0
        consecutiveDecodeFailures = 0
    }
}
