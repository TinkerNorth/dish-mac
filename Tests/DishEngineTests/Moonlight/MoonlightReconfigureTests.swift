// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import XCTest
@testable import DishCore
@testable import DishEngine

/// Regression tests for Moonlight screen-stream app switching, stale HDR metadata
/// clearing on teardown / SDR startup, `/resume` -> `/launch` fallback recovery,
/// and oversized `/appasset` rejection (P0-4 & P0-5).
@MainActor
final class MoonlightReconfigureTests: MoonlightManagerTestCase {

    func testStartScreenStreamWithDifferentAppIdDuringActiveStreamCancelsOldAndLaunchesNewApp() async {
        gateway.answerSecure("/applist", .init(status: 200, body: Self.twoApps))
        let mailbox = ScreenFrameMailbox()
        let config = makeConfig(width: 1920, height: 1080, fps: 60)

        manager.startScreenStream(hostId: host.id, appId: "1", appName: "Desktop", config: config, frameMailbox: mailbox)
        await manager.awaitQuiet()

        XCTAssertEqual(connection()?.phase, .streaming)
        XCTAssertNotNil(connection()?.mediaSession)
        XCTAssertEqual(connection()?.sessionAppId, "1")
        XCTAssertEqual(launches(), 1)
        XCTAssertEqual(cancels(), 0)

        // Switching to a different app while actively streaming must cancel app 1 and launch app 2.
        manager.startScreenStream(hostId: host.id, appId: "2", appName: "Steam", config: config, frameMailbox: mailbox)
        await manager.awaitQuiet()

        XCTAssertEqual(connection()?.phase, .streaming)
        XCTAssertNotNil(connection()?.mediaSession)
        XCTAssertEqual(connection()?.sessionAppId, "2")
        XCTAssertEqual(cancels(), 1)
        XCTAssertEqual(resumes(), 0)
        XCTAssertEqual(launches(), 2)
        XCTAssertTrue(gateway.queries("/launch").last?.contains("appid=2") ?? false)
    }

    func testReconfigureFallsBackToLaunchWhenResumeIsRejected() async {
        let mailbox = ScreenFrameMailbox()
        let initial = makeConfig(width: 1920, height: 1080, fps: 60)
        let upgraded = makeConfig(width: 2560, height: 1440, fps: 120)

        manager.startScreenStream(hostId: host.id, appId: "1", appName: "Desktop", config: initial, frameMailbox: mailbox)
        await manager.awaitQuiet()
        XCTAssertEqual(connection()?.phase, .streaming)
        XCTAssertEqual(launches(), 1)

        // Host rejects `/resume` (e.g. session expired or mode switch refused) -> clean `/launch` fallback.
        gateway.answerSecure("/resume", .init(status: 200, body: "<root status_code=\"400\" status_message=\"no session\"/>"))
        gateway.answerSecure("/launch", .init(status: 200, body: Self.launchOk))

        let applied = await manager.reconfigureScreenStream(hostId: host.id, config: upgraded, frameMailbox: mailbox)
        XCTAssertTrue(applied)
        XCTAssertEqual(resumes(), 1)
        XCTAssertEqual(launches(), 2)
        XCTAssertEqual(connection()?.phase, .streaming)
        XCTAssertNotNil(connection()?.mediaSession)
    }

    func testReconfigureUsesResumeDirectlyWhenHostAcceptsIt() async {
        let mailbox = ScreenFrameMailbox()
        let initial = makeConfig(width: 1920, height: 1080, fps: 60)
        let upgraded = makeConfig(width: 2560, height: 1440, fps: 120)

        manager.startScreenStream(hostId: host.id, appId: "1", appName: "Desktop", config: initial, frameMailbox: mailbox)
        await manager.awaitQuiet()
        gateway.answerSecure("/resume", .init(status: 200, body: Self.launchOk))

        let applied = await manager.reconfigureScreenStream(hostId: host.id, config: upgraded, frameMailbox: mailbox)
        XCTAssertTrue(applied)
        XCTAssertEqual(resumes(), 1)
        XCTAssertEqual(launches(), 1)
        XCTAssertEqual(connection()?.phase, .streaming)
        XCTAssertNotNil(connection()?.mediaSession)
    }

    func testTeardownAndSdrVideoReceiverStartClearStaleHdrMetadata() {
        let mailbox = ScreenFrameMailbox()
        let meta = sampleHdrMetadata()
        mailbox.setHdrMetadata(meta)
        XCTAssertEqual(mailbox.currentHdrMetadata.metadata, meta)

        let conn = MoonlightConnection(id: host.id, host: host)
        let media = MoonlightMediaSession(
            hostId: host.id,
            address: "127.0.0.1",
            ports: MoonlightStreamPorts(controlPort: 47999, videoPort: nil, audioPort: nil, connectData: 1, pingPayload: ""),
            config: makeConfig(width: 1920, height: 1080, fps: 60, hdr10: true),
            rikey: Data(repeating: 0x42, count: 16),
            rikeyId: 1,
            frameMailbox: mailbox,
            soundPlayer: ScreenAudioPlayer.silent,
            sendControl: { _ in }
        )
        conn.attachMediaSession(media)
        conn.teardown()
        XCTAssertNil(mailbox.currentHdrMetadata.metadata, "MoonlightConnection.teardown must clear stale HDR metadata")

        mailbox.setHdrMetadata(meta)
        let sdrReceiver = MoonlightVideoReceiver(
            config: MoonlightVideoReceiver.Config(
                address: "127.0.0.1",
                port: 0,
                pingPayload: "",
                codec: .hevc,
                width: 1920,
                height: 1080,
                fps: 60,
                initialHdr10: false,
                chroma444: false,
                videoKey: nil
            ),
            frameMailbox: mailbox,
            telemetryStore: ScreenTelemetryStore(),
            sendControl: { _ in }
        )
        sdrReceiver.start()
        defer { sdrReceiver.stop() }
        XCTAssertNil(mailbox.currentHdrMetadata.metadata, "Starting an SDR MoonlightVideoReceiver must clear stale HDR metadata")
    }

    private func makeConfig(width: Int, height: Int, fps: Int, hdr10: Bool = false) -> MoonlightStreamConfig {
        var cfg = MoonlightStreamConfig()
        cfg.width = width
        cfg.height = height
        cfg.fps = fps
        cfg.hdr10 = hdr10
        return cfg
    }

    private func sampleHdrMetadata() -> MoonlightHdrMetadata {
        MoonlightHdrMetadata(
            redX: 34000,
            redY: 16000,
            greenX: 13250,
            greenY: 34500,
            blueX: 7500,
            blueY: 3000,
            whitePointX: 15635,
            whitePointY: 16450,
            maxDisplayLuminance: 1000,
            minDisplayLuminance: 1,
            maxContentLightLevel: 800,
            maxFrameAverageLightLevel: 400
        )
    }

    func testFetchAppAssetRejectsOversizedPayloadAsUnavailable() async {
        gateway.answerSecure("/appasset", .payloadTooLarge)
        let result = await manager.fetchAppAsset(host, appId: "42")
        XCTAssertEqual(result, .unavailable)
    }
}
