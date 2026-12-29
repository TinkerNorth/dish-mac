// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import Foundation
import XCTest
@testable import DishEngine

/// End-to-end engine regression tests covering pairing continuity (no premature
/// Paired promotion, no code wipe on navigation, Path A/B isolation, fresh PIN
/// on Try again) and D-96 Play window flows (telemetry persistence, Leave stream,
/// Close app, 8 s / `stillRunning` escalation, Force close `?force=true`, and
/// transient 3 s Sound off banner).
@MainActor
final class AppModelCriticalFlowTests: XCTestCase {

    private var satellite: FakeSatellite!
    private var ports: FakeSatellite.Ports!
    private var defaults: UserDefaults!
    private var defaultsName: String!
    private var store: ConnectionStore!
    private var model: AppContainer!

    override func setUp() async throws {
        try await super.setUp()
        satellite = try FakeSatellite()
        ports = try satellite.start()
        try satellite.requireHTTPSTransport()
        defaultsName = "dish.critical.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: defaultsName)
        store = ConnectionStore(defaults: defaults, keyStore: InMemoryKeyStore())
        model = AppContainer(
            store: store,
            defaults: defaults,
            discovery: WifiConnectionManager.DiscoveryPaths { WifiConnectionManager.ScanResult(broadcast: [], mdns: []) },
            approvalPolling: WifiConnectionManager.ApprovalPolling(intervalMs: 50, timeoutMs: 20000)
        )
    }

    override func tearDown() async throws {
        for id in model.wifi.connections.keys {
            model.wifi.disconnect(id: id)
        }
        model.screen.stop()
        model = nil
        satellite.stop()
        defaults.removePersistentDomain(forName: defaultsName)
        try await super.tearDown()
    }

    private var server: DiscoveredServer {
        DiscoveredServer(
            name: "Desk PC",
            ip: "127.0.0.1",
            udpPort: Int(ports.udp),
            pairPort: Int(ports.rest),
            httpPort: Int(ports.rest),
            machineId: satellite.machineId
        )
    }

    private func waitUntil(timeout: TimeInterval = 5, _ predicate: () -> Bool) async -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if predicate() {
                return true
            }
            try? await Task.sleep(nanoseconds: 20_000_000)
        }
        return predicate()
    }

    // MARK: - Pairing continuity regressions

    func testPairingStaysInFoundPreservesCodeAcrossNavigationIsolatesPathAErrorsAndMintsFreshPin() async throws {
        model.wifi.publishScan([server])
        XCTAssertEqual(model.connections.connections, [], "unpaired PC starts out of Paired")
        XCTAssertEqual(model.discoveredConnections.map(\.id), [server.id], "PC starts in Found on network")

        // Click Pair: must NOT promote into Paired, must show 4-digit Path B code.
        model.pairConnection(server.id)
        let polled = await waitUntil { self.satellite.pairStatusPolls >= 1 }
        XCTAssertTrue(polled)
        let initialPin = try XCTUnwrap(model.openPairing?.attempt.clientPin)
        XCTAssertEqual(initialPin.count, 4)
        XCTAssertEqual(model.connections.connections, [], "unpaired PC must NEVER be promoted into Paired mid-pairing")
        XCTAssertEqual(model.discoveredConnections.map(\.id), [server.id], "PC remains in Found on network while pairing")

        // Navigating away from Connections (e.g. pushing PcDetailPage) must NOT cancel pairing or clear PIN.
        model.pageAppeared(.connections)
        model.pageDisappeared(.connections)
        XCTAssertEqual(model.openPairing?.server.id, server.id, "leaving Connections must keep pairing active")
        XCTAssertEqual(model.openPairing?.attempt.clientPin, initialPin, "4-digit PIN must survive navigation")
        XCTAssertEqual(model.openPairing?.attempt.phase, .awaiting)
        XCTAssertNotNil(model.wifi.approvalPolls[server.id])

        // Wrong Path A PIN sets inline error without clearing Path B code or poll.
        model.submitPin(server.id, pin: "0000")
        let rejected = await waitUntil { self.model.openPairing?.attempt.rejection == .wrongPin }
        XCTAssertTrue(rejected)
        XCTAssertEqual(model.openPairing?.attempt.clientPin, initialPin, "Path A error must not wipe Path B PIN")
        XCTAssertEqual(model.openPairing?.attempt.phase, .awaiting, "Path B must remain awaiting after wrong Path A PIN")
        XCTAssertNotNil(model.wifi.approvalPolls[server.id])

        // Decline -> Try again (newCode) must mint a brand-new 4-digit PIN.
        satellite.denyClientPin()
        let declined = await waitUntil { self.model.openPairing?.attempt.phase == .declined }
        XCTAssertTrue(declined)
        model.newCode(server.id)
        let freshPin = try XCTUnwrap(model.openPairing?.attempt.clientPin)
        XCTAssertEqual(freshPin.count, 4)
        XCTAssertNotEqual(freshPin, initialPin, "Try again must always mint a fresh 4-digit PIN")
        let refiled = await waitUntil { self.satellite.lastClientPin == freshPin }
        XCTAssertTrue(refiled)

        // Operator approval moves PC cleanly from Found on network into Paired.
        satellite.approveClientPin()
        let paired = await waitUntil {
            self.model.connections.connections.contains(where: { $0.id == self.server.id })
                && self.model.openPairing == nil
        }
        XCTAssertTrue(paired, "approved PC transitions cleanly into Paired and closes pairing")
        XCTAssertFalse(model.discoveredConnections.contains(where: { $0.id == server.id }))
    }

    // MARK: - D-96 Play telemetry persistence, Leave stream, Close app & Force close

    func testPlayTelemetryHudDefaultsOffAndPersistsAcrossRestart() {
        XCTAssertFalse(model.playTelemetryHudEnabled, "D-96: Telemetry HUD defaults Off")
        XCTAssertFalse(defaults.bool(forKey: "play_telemetry_hud_enabled"))

        model.togglePlayTelemetryHud()
        XCTAssertTrue(model.playTelemetryHudEnabled)
        XCTAssertTrue(defaults.bool(forKey: "play_telemetry_hud_enabled"))

        // Re-instantiate store over same UserDefaults to prove persistence.
        let reloaded = PlayTelemetryPreferenceStore(defaults: defaults)
        XCTAssertTrue(reloaded.state)

        model.setPlayTelemetryHudEnabled(false)
        XCTAssertFalse(model.playTelemetryHudEnabled)
        XCTAssertFalse(defaults.bool(forKey: "play_telemetry_hud_enabled"))
    }

    func testLeaveStreamCloseAppStillRunningAndForceCloseWireFlow() async throws {
        let (id, streamJSON) = try await openLiveSteamStream()

        // 1. Close app sends graceful DELETE /api/screen/apps/steamBigPicture.
        satellite.screenStateJSON = makeSteamScreenJSON(
            epoch: 21,
            running: true,
            closing: true,
            closeState: "closing",
            streamJSON: streamJSON
        )
        await model.screen.closeApp(connectionId: id, appId: "steamBigPicture", appName: "Steam Big Picture")
        XCTAssertEqual(satellite.screenDeletes, ["steamBigPicture"])
        XCTAssertEqual(satellite.screenForceDeletes, [])
        XCTAssertEqual(model.screenSnapshots[id]?.closingAppId, "steamBigPicture")

        // 2. Server reporting closeState == "stillRunning" immediately escalates to Force close.
        satellite.screenStateJSON = makeSteamScreenJSON(
            epoch: 22,
            running: true,
            closing: false,
            closeState: "stillRunning",
            streamJSON: streamJSON
        )
        await model.screen.refresh(connectionId: id)
        XCTAssertEqual(model.screenSnapshots[id]?.stillRunningAppId, "steamBigPicture")
        XCTAssertEqual(model.screenSnapshots[id]?.stillRunningAppName, "Steam Big Picture")

        // 3. Force close sends DELETE /api/screen/apps/steamBigPicture?force=true.
        satellite.screenStateJSON = makeSteamScreenJSON(
            epoch: 23,
            running: false,
            closing: false,
            closeState: "none",
            streamJSON: nil
        )
        await model.screen.forceCloseApp(connectionId: id, appId: "steamBigPicture", appName: "Steam Big Picture")
        XCTAssertEqual(satellite.screenForceDeletes, ["steamBigPicture"])
        XCTAssertNil(model.screenSnapshots[id]?.stillRunningAppId)
        XCTAssertNil(model.screenSnapshots[id]?.stillRunningAppName)

        // 4. Leave stream sends POST /api/screen {"video":"none"} without closing the app.
        let postsBeforeLeave = satellite.screenPosts.count
        await model.screen.stopPicture(connectionId: id, alsoStopSoundHere: false)
        XCTAssertEqual(satellite.screenPosts.count, postsBeforeLeave + 1)
        XCTAssertEqual(satellite.screenPosts.last?["video"] as? String, "none")
    }

    private func openLiveSteamStream() async throws -> (id: String, streamJSON: String) {
        satellite.allowScreen = true
        store.remember(server)
        model.beginPairing(server)
        model.submitPin(server.id, pin: satellite.operatorPin)
        let connected = await waitUntil { self.model.wifi.get(self.server.id)?.state == .live }
        XCTAssertTrue(connected)

        let viewer = try XCTUnwrap(model.screen.ensureViewer())
        let id = server.id
        let streamJSON = """
        {"id":701,"port":\(ports.udp),"salt":"00112233445566778899aabbccddeeff",
         "viewerTag":"\(viewer.tagHex)","aead":"chacha20poly1305",
         "captureStrategy":"virtual",
         "video":{"codec":"hevc","width":1920,"height":1080,"fps":60},
         "audio":{"codec":"opus","sampleRate":48000,"channels":2,"frameUs":5000},
         "reportEveryFrames":15,"maxFrameBytes":524288}
        """
        satellite.screenStateJSON = makeSteamScreenJSON(
            epoch: 20,
            running: true,
            closing: false,
            closeState: "none",
            streamJSON: streamJSON
        )
        await model.screen.refresh(connectionId: id)
        XCTAssertTrue(model.playWindowFacts.isOpen)
        XCTAssertEqual(model.playWindowFacts.appId, "steamBigPicture")
        XCTAssertFalse(model.playWindowFacts.isDesktop)
        return (id, streamJSON)
    }

    private func makeSteamScreenJSON(
        epoch: Int,
        running: Bool,
        closing: Bool,
        closeState: String,
        streamJSON: String?
    ) -> String {
        let appField = running ? #"{"id":"steamBigPicture","state":"running"}"# : "null"
        let videoField = streamJSON != nil ? #"{"on":"self"}"# : #"{"on":"none"}"#
        let audioField = streamJSON != nil ? #"{"on":"self","route":"picture"}"# : #"{"on":"none","route":"picture"}"#
        let streamClause = streamJSON.map { ",\"stream\":\($0)" } ?? ""
        return """
        {"epoch":\(epoch),
         "apps":[
           {"id":"desktop","kind":"desktop","name":"Desktop","running":true},
           {"id":"steamBigPicture","kind":"steamBigPicture","name":"Steam Big Picture",
            "running":\(running),"closing":\(closing),"closeState":"\(closeState)"}
         ],
         "app":\(appField),
         "video":\(videoField),
         "audio":\(audioField)\(streamClause),
         "ended":null}
        """
    }

    func testSoundOffBannerAutoClearsAfterThreeSecondsReturningToZeroRestChrome() {
        let id = server.id
        model.screen.armSoundOffBanner(for: id, now: Date())
        XCTAssertEqual(model.screenSnapshots[id]?.soundOffBannerActive, true)
        model.screen.maintenanceTick(now: Date().addingTimeInterval(3.2))
        XCTAssertEqual(model.screenSnapshots[id]?.soundOffBannerActive, false)
    }
}
