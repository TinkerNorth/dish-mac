// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import Foundation
import XCTest

final class ScreenCoreTests: XCTestCase {

    // MARK: - ReplayWindow

    func testReplayWindowAcceptsReorderingDropsDuplicatesAndTracksMaxLossRun() {
        var window = ReplayWindow()
        XCTAssertTrue(window.shouldAccept(0))
        window.commit(0, nowUs: 100)
        XCTAssertFalse(window.shouldAccept(0), "duplicate packet must be dropped")
        XCTAssertEqual(window.maxLossRun(nowUs: 100), 0)

        window.commit(5, nowUs: 200)
        XCTAssertEqual(window.maxLossRun(nowUs: 200), 4)

        XCTAssertTrue(window.shouldAccept(3))
        window.commit(3, nowUs: 300)
        XCTAssertFalse(window.shouldAccept(3))
        XCTAssertEqual(window.maxLossRun(nowUs: 300), 2)
        XCTAssertEqual(window.maxLossRun(nowUs: 1_200_500), 0)

        let far: UInt64 = 20000
        window.commit(far, nowUs: 2_000_000)
        XCTAssertTrue(window.shouldAccept(far - 16384))
        XCTAssertFalse(window.shouldAccept(far - 16385))
        window.commit(far - 16384, nowUs: 2_000_001)
        XCTAssertFalse(window.shouldAccept(far - 16384))

        // Word-boundary check: advancing from 63 to 16447 must keep bit 63 set; 16448 evicts it.
        var boundary = ReplayWindow()
        boundary.commit(63, nowUs: 10)
        boundary.commit(16447, nowUs: 20)
        XCTAssertFalse(boundary.shouldAccept(63), "63 is already committed inside the 16,384 window")
        XCTAssertTrue(boundary.shouldAccept(64))
        boundary.commit(16448, nowUs: 30)
        XCTAssertFalse(boundary.shouldAccept(63), "63 fell out of the 16,384 window")
        XCTAssertTrue(boundary.shouldAccept(64), "64 is at exact edge highest - 16384")
    }

    // MARK: - FrameStore (Rules 1-5)

    private func makeVideoPacket(
        frame: UInt32,
        refFrame: UInt32,
        keyframe: Bool,
        frameBytes: Int,
        dataShards: Int = 1,
        parityShards: Int = 0,
        shard: Int = 0,
        payload: Data
    ) -> ScreenVideoPacket {
        ScreenVideoPacket(
            flags: keyframe ? [.keyframe] : [],
            frame: frame,
            refFrame: refFrame,
            frameBytes: UInt32(frameBytes),
            dataShards: UInt16(dataShards),
            parityShards: UInt16(parityShards),
            shard: UInt16(shard),
            sendTimeUs: frame * 1000,
            captureAgeUs: 300,
            payload: payload
        )
    }

    func testFrameStoreRebuildsFromParityAndTracksAckFrame() throws {
        var store = FrameStore()
        let frame1 = Data((0 ..< 4000).map { UInt8($0 & 0xFF) })
        let flight1 = try XCTUnwrap(ShardRebuild.flightShards(frame: frame1, shardLimit: 1140, parityShards: 2))
        XCTAssertEqual(flight1.plan.dataShards, 4)

        for idx in [1, 2, 3, 4] {
            let pkt = makeVideoPacket(
                frame: 1,
                refFrame: 0,
                keyframe: true,
                frameBytes: frame1.count,
                dataShards: flight1.plan.dataShards,
                parityShards: 2,
                shard: idx,
                payload: flight1.shards[idx]
            )
            let step = store.ingestVideo(pkt, arrivalUs: UInt64(10000 + idx * 10))
            if idx == 4 {
                XCTAssertEqual(step.completedCount, 1)
                XCTAssertEqual(step.readyFrames.first?.data, frame1)
                XCTAssertFalse(store.needsKeyframe)
            } else {
                XCTAssertTrue(step.readyFrames.isEmpty)
            }
        }
        store.markDecoded(frame: 1)
        XCTAssertEqual(store.ackFrame, 1)
        XCTAssertEqual(store.ackMask, 0)
    }

    func testFrameStoreTracksUnseenGapsDropsStaleFramesAndUpdatesAckMask() {
        var store = FrameStore()
        let key1 = makeVideoPacket(frame: 1, refFrame: 0, keyframe: true, frameBytes: 100, payload: Data(repeating: 0x01, count: 100))
        _ = store.ingestVideo(key1, arrivalUs: 10000)
        store.markDecoded(frame: 1)

        let pkt3 = makeVideoPacket(frame: 3, refFrame: 2, keyframe: false, frameBytes: 500, payload: Data(repeating: 0xAA, count: 500))
        XCTAssertTrue(store.ingestVideo(pkt3, arrivalUs: 20000).readyFrames.isEmpty)
        XCTAssertNil(store.currentLateGap(nowUs: 20500))
        XCTAssertEqual(store.pollLateGap(nowUs: 21100), FrameGapReport(gapFrame: 2, needed: []))

        let pkt4 = makeVideoPacket(frame: 4, refFrame: 0, keyframe: true, frameBytes: 600, payload: Data(repeating: 0x55, count: 600))
        XCTAssertEqual(store.ingestVideo(pkt4, arrivalUs: 22000).readyFrames.map(\.frame), [4])
        XCTAssertNil(store.currentLateGap(nowUs: 25000))

        store.markDecoded(frame: 4)
        XCTAssertEqual(store.ackFrame, 4)
        XCTAssertEqual(store.ackMask, 0b100)
    }

    func testIdleMarksMissingTailLate() throws {
        var store = FrameStore()
        let frame1 = Data(repeating: 0x11, count: 3000)
        let flight = try XCTUnwrap(ShardRebuild.flightShards(frame: frame1, shardLimit: 1140, parityShards: 0))
        let pkt = makeVideoPacket(frame: 1, refFrame: 0, keyframe: true, frameBytes: 3000, dataShards: 3, payload: flight.shards[0])
        _ = store.ingestVideo(pkt, arrivalUs: 1000)
        _ = store.ingestIdle(ScreenIdlePacket(state: .quiet, newestFrame: 1, sendTimeUs: 200), arrivalUs: 2000)
        XCTAssertTrue(store.hasUnreportedOverdueFrame)
        XCTAssertNil(store.currentLateGap(nowUs: 2500))
        XCTAssertEqual(store.pollLateGap(nowUs: 3100), FrameGapReport(gapFrame: 1, needed: [2]))
        XCTAssertFalse(store.hasUnreportedOverdueFrame)
    }

    // MARK: - DecoderLoad

    func testDecoderLoadTracksBehindDecode10usGuessCeilingAndStall() {
        var load = DecoderLoad()
        XCTAssertEqual(load.onSubmit(nowUs: 0), .none)
        XCTAssertEqual(load.onOutput(nowUs: 5000), .none)

        _ = load.onSubmit(nowUs: 10000)
        _ = load.onSubmit(nowUs: 20000)
        _ = load.onSubmit(nowUs: 30000)
        XCTAssertEqual(load.onSubmit(nowUs: 40000), .behindChanged(true))

        XCTAssertEqual(load.onOutput(nowUs: 50000), .none)
        XCTAssertEqual(load.onOutput(nowUs: 75000), .none)
        XCTAssertEqual(load.decode10us(nowUs: 75000), 2500)
        XCTAssertEqual(load.onOutput(nowUs: 100_000), .behindChanged(false))
        XCTAssertEqual(load.decode10us(nowUs: 2_200_000), 0)

        load.reset()
        _ = load.onSubmit(nowUs: 0)
        _ = load.onOutput(nowUs: 1000)
        _ = load.onSubmit(nowUs: 2000)
        _ = load.onSubmit(nowUs: 3000)
        _ = load.onSubmit(nowUs: 4000)
        XCTAssertEqual(load.onSubmit(nowUs: 5000), .behindChanged(true))
        XCTAssertEqual(load.tick(nowUs: 105_000), .behindChanged(false))
        XCTAssertTrue(load.minHoldIsGuess)

        XCTAssertEqual(load.onOutput(nowUs: 110_000), .behindChanged(true))
        XCTAssertFalse(load.minHoldIsGuess)
        XCTAssertEqual(load.minHold, 0)
        XCTAssertTrue(load.isBehind)
        XCTAssertEqual(load.tick(nowUs: 2_110_000), .stalled)
    }

    // MARK: - WindowedMinimum & PathBehindTracker (M8)

    func testWindowedMinimumHandles32BitWrapAndPathBehindEdges() {
        var tracker = PathBehindTracker()
        let interval: UInt64 = 16667
        let baseArrival: UInt64 = 0xFFFF_F000
        let baseSend: UInt32 = 0xFFFF_E000

        XCTAssertFalse(tracker.observeDatagram(arrivalUs: baseArrival, sendTimeUs: baseSend, frameIntervalUs: interval))
        let lateArrival = baseArrival + 50000
        let lateSend = baseSend &+ 25000
        XCTAssertTrue(tracker.observeDatagram(arrivalUs: lateArrival, sendTimeUs: lateSend, frameIntervalUs: interval))
        XCTAssertTrue(tracker.isPathBehind)
        tracker.noteReportSent(atUs: lateArrival)

        let earlyNext = tracker.observeDatagram(
            arrivalUs: lateArrival + 5000,
            sendTimeUs: lateSend &+ 5000,
            frameIntervalUs: interval
        )
        XCTAssertFalse(earlyNext)
        let pacedNext = tracker.observeDatagram(
            arrivalUs: lateArrival + interval,
            sendTimeUs: lateSend &+ UInt32(interval),
            frameIntervalUs: interval
        )
        XCTAssertTrue(pacedNext)
        tracker.noteReportSent(atUs: lateArrival + interval)

        let recovered = tracker.observeDatagram(
            arrivalUs: lateArrival + 20000,
            sendTimeUs: baseSend &+ 70000,
            frameIntervalUs: interval
        )
        XCTAssertTrue(recovered)
        XCTAssertFalse(tracker.isPathBehind)
    }

    func testWindowedMinimumRingBufferPrunesAcrossManyWrapCycles() {
        var win = WindowedMinimum(windowUs: 1000)
        for i in UInt64(0) ..< 500 {
            let arrival = i * 100
            let send = UInt32(truncatingIfNeeded: arrival &- (i % 7) * 50)
            _ = win.observe(arrivalUs: arrival, sendTimeUs: send)
        }
        XCTAssertNotNil(win.minimum)
    }

    // MARK: - StreamClock

    func testStreamClockKeepsShortestRttAndEstimatesCaptureToDisplayLatency() {
        var clock = StreamClock()
        let pong1 = ScreenPongPacket(seq: 1, clientTimeUs: 10000, hostReceiveUs: 1_011_000, hostSendUs: 1_011_100)
        XCTAssertTrue(clock.recordPong(pong1, receivedAtUs: 12100))
        XCTAssertEqual(clock.bestRttUs, 2000)
        XCTAssertEqual(clock.clockOffsetUs, 1_000_000)

        let pong2 = ScreenPongPacket(seq: 2, clientTimeUs: 20000, hostReceiveUs: 1_025_000, hostSendUs: 1_025_100)
        XCTAssertFalse(clock.recordPong(pong2, receivedAtUs: 30100))
        XCTAssertEqual(clock.estimatedLatencyMs(sendTimeUs: 1_055_000, captureAgeUs: 5000, displayedAtUs: 64000), 14)
    }

    // MARK: - ScreenModels & ScreenDecisions

    func testScreenModelsLenientlyFallBackOnUnknownWireValues() throws {
        let json = """
        {
          "epoch": 9,
          "apps": [{"id":"custom","kind":"futureLauncher","name":"Custom","running":true}],
          "video": {"on": "hologram"},
          "audio": {"on": "telepathy", "route": "quantum"},
          "ended": {"reason": "cosmicRay", "what": "smell", "epoch": 8}
        }
        """
        let state = try JSONDecoder().decode(ScreenStateResponse.self, from: Data(json.utf8))
        XCTAssertEqual(state.epoch, 9)
        XCTAssertEqual(state.apps.first?.kind, .unknown("futureLauncher"))
        XCTAssertEqual(state.video, .none)
        XCTAssertEqual(state.audio.on, .none)
        XCTAssertNil(state.audio.route)
        XCTAssertEqual(state.ended?.reason, .stopped)
        XCTAssertNil(state.ended?.what)
    }

    func testDesktopShowingHereA34AndOrphanCleanup() {
        let access = ScreenAccessFacts(
            hostScreenPresent: true,
            hostScreenSupported: true,
            hostScreenAvailable: true,
            hostSoundSupported: true,
            hostSoundAvailable: true,
            screenGranted: true
        )
        let viewerTag = "1e79070dc43a730d"
        let offer = ScreenStreamOffer(id: 7, port: 9880, salt: "aa", viewerTag: viewerTag, aead: .chacha20poly1305)
        let showingHere = ScreenStateResponse(
            epoch: 10,
            app: ScreenCurrentApp(id: "steamBigPicture", state: .running),
            video: .selfDevice,
            audio: ScreenAudioState(on: .selfDevice, route: .picture),
            stream: offer
        )
        let a34 = ScreenDecisions.desktopPlayCard(
            connection: .connected,
            access: access,
            state: showingHere,
            heldViewerTagHex: viewerTag,
            pendingTilePress: false,
            localEnding: nil
        )
        XCTAssertEqual(a34.status, .showingHere)
        XCTAssertTrue(a34.showStop)
        XCTAssertFalse(a34.showSoundHere)
        XCTAssertEqual(a34.selectedAppId, "steamBigPicture")

        let orphaned = ScreenDecisions.desktopPlayCard(
            connection: .connected,
            access: access,
            state: showingHere,
            heldViewerTagHex: "0000000000000000",
            pendingTilePress: false,
            localEnding: nil
        )
        XCTAssertEqual(orphaned.status, .ready)
        XCTAssertFalse(orphaned.showStop)
        XCTAssertEqual(ScreenDecisions.orphanCleanupDelta(state: showingHere), ScreenWriteDelta(video: "none", audio: nil))
    }

    func testSparseWriteDeltasFollowContractRules() {
        let onTv = ScreenStateResponse(
            app: ScreenCurrentApp(id: "steamBigPicture", state: .running),
            video: .cast(target: "cast:1", name: "Living room TV", sentBy: .selfDevice),
            audio: ScreenAudioState(on: .none, route: .off)
        )
        XCTAssertEqual(
            ScreenDecisions.writeDelta(for: .playApp(appId: "playnite"), currentState: onTv, viewer: nil, keepStreamId: nil),
            ScreenWriteDelta(app: "playnite", video: nil, audio: nil)
        )
        XCTAssertEqual(
            ScreenDecisions.writeDelta(for: .showHere, currentState: onTv, viewer: nil, keepStreamId: 7),
            ScreenWriteDelta(app: nil, video: "self", audio: "picture", keep: 7, viewer: nil)
        )
        XCTAssertEqual(
            ScreenDecisions.writeDelta(for: .systemStoppedSound, currentState: onTv, viewer: nil, keepStreamId: nil),
            ScreenWriteDelta(audio: "none")
        )
    }
}

final class ScreenCoreBoundsTests: XCTestCase {

    private func makeVideoPacket(
        frame: UInt32,
        refFrame: UInt32,
        keyframe: Bool,
        frameBytes: Int,
        dataShards: Int = 1,
        shard: Int = 0,
        payload: Data
    ) -> ScreenVideoPacket {
        ScreenVideoPacket(
            flags: keyframe ? [.keyframe] : [],
            frame: frame,
            refFrame: refFrame,
            frameBytes: UInt32(frameBytes),
            dataShards: UInt16(dataShards),
            parityShards: 0,
            shard: UInt16(shard),
            sendTimeUs: frame * 1000,
            captureAgeUs: 300,
            payload: payload
        )
    }

    func testShardPlanRejectsZeroLengthTrailingShardAndFrameStoreDropsInvalidBeforeMutating() {
        XCTAssertNil(ShardPlan(frameBytes: 2, dataShards: 3))
        XCTAssertNil(ShardPlan(frameBytes: 100, dataShards: 101))

        var store = FrameStore()
        let bogus = makeVideoPacket(
            frame: 500,
            refFrame: 0,
            keyframe: true,
            frameBytes: 100,
            dataShards: 1,
            shard: 0,
            payload: Data(repeating: 0xCC, count: 999)
        )
        let step = store.ingestVideo(bogus, arrivalUs: 1000)
        XCTAssertTrue(step.readyFrames.isEmpty)
        XCTAssertEqual(store.highestFrame, 0)
        XCTAssertNil(store.currentLateGap(nowUs: 50000))
        XCTAssertFalse(store.hasUnreportedOverdueFrame)

        let goodPart = makeVideoPacket(
            frame: 1,
            refFrame: 0,
            keyframe: true,
            frameBytes: 2000,
            dataShards: 2,
            shard: 0,
            payload: Data(repeating: 0xAA, count: 1000)
        )
        _ = store.ingestVideo(goodPart, arrivalUs: 2000)
        let conflicting = makeVideoPacket(
            frame: 1,
            refFrame: 0,
            keyframe: false,
            frameBytes: 2000,
            dataShards: 2,
            shard: 1,
            payload: Data(repeating: 0xBB, count: 1000)
        )
        XCTAssertTrue(store.ingestVideo(conflicting, arrivalUs: 2500).readyFrames.isEmpty)
    }

    func testFrameStoreBoundsPartialFramesAndPrunesSubmittedHistory() {
        var store = FrameStore()
        for frame in UInt32(1) ... 200 {
            let pkt = makeVideoPacket(
                frame: frame,
                refFrame: frame - 1,
                keyframe: false,
                frameBytes: 2000,
                dataShards: 2,
                shard: 0,
                payload: Data(repeating: 0x01, count: 1000)
            )
            _ = store.ingestVideo(pkt, arrivalUs: UInt64(frame) * 1000)
        }
        XCTAssertLessThanOrEqual(store.highestFrame, 64)

        store.resetDecoderState()
        for frame in UInt32(1) ... 400 {
            let pkt = makeVideoPacket(
                frame: frame,
                refFrame: 0,
                keyframe: true,
                frameBytes: 100,
                payload: Data(repeating: 0x02, count: 100)
            )
            _ = store.ingestVideo(pkt, arrivalUs: UInt64(frame) * 16000)
            store.markDecoded(frame: frame)
        }
        XCTAssertEqual(store.ackFrame, 400)
    }
}
