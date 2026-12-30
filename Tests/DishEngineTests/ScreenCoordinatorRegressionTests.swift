// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.
//
// Regression tests for protocol-6 ScreenCoordinator security, lifecycle,
// Now Playing, revocation, closing timeout, and quit-flush guarantees.

import DishCore
import DishKernelProbes
import Foundation
import XCTest
@testable import DishEngine

private final class NoopWakeInhibitor: WakeInhibitor {
    private(set) var held: KeepAwakeReach = .none
    func hold(_ reach: KeepAwakeReach, reason _: String) {
        held = reach
    }

    func release() {
        held = .none
    }
}

@MainActor
private final class SpyNowPlaying: ScreenNowPlayingGateway {
    private(set) var states: [ScreenNowPlayingState] = []
    func update(
        state: ScreenNowPlayingState,
        onPlay _: @escaping @MainActor () -> Void,
        onPause _: @escaping @MainActor () -> Void
    ) {
        states.append(state)
    }
}

/// Started and stopped on the audio player's queue, triggered from the test's.
private final class StubRouteMonitor: ScreenOutputRouteMonitoring, Sendable {
    private let handler = TestLockedBox<(@Sendable () -> Void)?>(nil)

    var isListening: Bool {
        handler.get() != nil
    }

    func start(onOutputLost: @escaping @Sendable () -> Void) {
        handler.set(onOutputLost)
    }

    func stop() {
        handler.set(nil)
    }

    func triggerLost() {
        handler.get()?()
    }
}

private final class StubAudioPort: ScreenAudioOutputPort {
    func start() -> Bool {
        true
    }

    func stop() {}
}

@MainActor
final class ScreenCoordinatorRegressionTests: XCTestCase {

    func testConcurrentApplyStateOpensSameStreamAtMostOnce() async throws {
        let (sat, manager, id, cleanup) = try await makeLiveEnvironment()
        defer { cleanup() }
        let bridge = ClosureScreenHostBridge()
        let coordinator = makeCoordinator(wifi: manager, hostBridge: bridge)
        coordinator.start()
        defer { coordinator.stop() }

        var created: [(String, UInt32)] = []
        bridge.onEvent = { event in
            if case let .sessionCreated(cid, sid) = event {
                created.append((cid, sid))
            }
        }

        let viewer = try XCTUnwrap(coordinator.ensureViewer())
        let state = makeSelfVideoState(epoch: 20, streamId: 42, viewerTag: viewer.tagHex)

        // Simulate concurrent POST /api/screen response + 0x0018 SCREEN_STATE GET carrying identical stream.id = 42.
        async let first: Void = coordinator.applyState(state, for: id)
        async let second: Void = coordinator.applyState(state, for: id)
        _ = await (first, second)

        XCTAssertEqual(created.count, 1, "same (connectionId, streamId) must never open twice")
        XCTAssertEqual(created.first?.0, id)
        XCTAssertEqual(created.first?.1, 42)
        _ = sat
    }

    func testLinkTransitionsRunPendingTilePressAndCloseWindowOnSessionLoss() async throws {
        let (sat, manager, conn, cleanup) = try makeDisconnectedEnvironment()
        defer { cleanup() }
        let id = conn.id
        let nowPlaying = SpyNowPlaying()
        let bridge = ClosureScreenHostBridge()
        let coordinator = makeCoordinator(wifi: manager, hostBridge: bridge, nowPlaying: nowPlaying)
        var closeCount = 0
        bridge.onEvent = { event in
            if event == .closePlayWindow {
                closeCount += 1
            }
        }
        coordinator.start()
        defer { coordinator.stop() }

        await coordinator.playApp(connectionId: id, appId: "steamBigPicture")
        let deadline = Date().addingTimeInterval(5.0)
        while sat.screenPosts.isEmpty, Date() < deadline {
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTAssertEqual(sat.screenPosts.first?["app"] as? String, "steamBigPicture")
        XCTAssertGreaterThanOrEqual(sat.screenGets, 1)

        let viewer = try XCTUnwrap(coordinator.ensureViewer())
        await coordinator.applyState(makeSelfVideoState(epoch: 3, streamId: 88, viewerTag: viewer.tagHex), for: id)
        XCTAssertTrue(coordinator.playWindow.isOpen)

        conn.parkStaleAwaitingRetry()
        XCTAssertNil(coordinator.activeSession)
        XCTAssertFalse(coordinator.playWindow.isOpen)
        XCTAssertGreaterThanOrEqual(closeCount, 1)
        XCTAssertEqual(coordinator.snapshots[id]?.localEnding, .connectionLost)
        XCTAssertEqual(nowPlaying.states.last, .inactive)
    }

    func testHeadphoneUnplugOnStandaloneSoundWithoutPictureLeavesNowPlayingPaused() async throws {
        let (sat, manager, id, cleanup) = try await makeLiveEnvironment()
        defer { cleanup() }
        let routeMonitor = StubRouteMonitor()
        let nowPlaying = SpyNowPlaying()
        let coordinator = ScreenCoordinator(
            wifi: manager,
            hostBridge: ClosureScreenHostBridge(nowPlayingTitleProvider: { "PC sound" }),
            displayWake: ScreenDisplayWakeController(inhibitor: NoopWakeInhibitor()),
            nowPlaying: nowPlaying,
            ticker: ManualTicker(),
            audioPlayerFactory: { channels in
                ScreenAudioPlayer(channels: channels, outputFactory: { _ in StubAudioPort() }, routeMonitor: routeMonitor)
            }
        )
        coordinator.start()
        defer { coordinator.stop() }

        let viewer = try XCTUnwrap(coordinator.ensureViewer())
        await coordinator.applyState(makeSoundAloneNoPictureState(epoch: 4, streamId: 91, viewerTag: viewer.tagHex), for: id)
        XCTAssertEqual(nowPlaying.states.last, .playing(title: "PC sound"))
        let listenDeadline = Date().addingTimeInterval(3.0)
        while !routeMonitor.isListening, Date() < listenDeadline {
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTAssertTrue(routeMonitor.isListening, "the session starts its audio player after applyState returns")

        sat.screenStateJSON = """
        {"epoch":5,
         "apps":[{"id":"desktop","kind":"desktop","name":"Desktop","running":true}],
         "app":{"id":"desktop","state":"running"},
         "video":{"on":"none"},
         "audio":{"on":"none","route":"picture"},
         "ended":null}
        """

        routeMonitor.triggerLost()
        let paused = ScreenNowPlayingState.paused(title: "PC sound")
        let deadline = Date().addingTimeInterval(3.0)
        while sat.screenPosts.isEmpty || nowPlaying.states.last != paused, Date() < deadline {
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTAssertEqual(sat.screenPosts.last?["audio"] as? String, "none")
        XCTAssertEqual(nowPlaying.states.last, paused)
    }

    func testSilent200SoundStillRunningThreeSecondClearAndQuitFlush() async throws {
        let (sat, manager, id, cleanup) = try await makeLiveEnvironment()
        defer { cleanup() }
        let bridge = ClosureScreenHostBridge()
        let coordinator = makeCoordinator(wifi: manager, hostBridge: bridge)
        var toasts: [SoundEndedMessage] = []
        bridge.onEvent = {
            if case let .soundEndedToast(msg) = $0 {
                toasts.append(msg)
            }
        }
        coordinator.start()
        defer { coordinator.stop() }

        sat.screenStateJSON = """
        {"epoch":10,"apps":[{"id":"desktop","kind":"desktop","name":"Desktop","running":true}],
         "app":{"id":"desktop","state":"running"},"video":{"on":"none"},
         "audio":{"on":"none","route":"picture"},"ended":null}
        """
        await coordinator.setSoundHere(connectionId: id)
        XCTAssertEqual(coordinator.snapshots[id]?.couldntPlaySound, true)
        XCTAssertEqual(toasts.last, .couldntPlaySound)

        sat.screenStateJSON = """
        {"epoch":11,"apps":[{"id":"desktop","kind":"desktop","name":"Desktop","running":true},
          {"id":"steamBigPicture","kind":"steamBigPicture","name":"Steam Big Picture","running":true,"closing":true}],
         "app":{"id":"steamBigPicture","state":"running"},"video":{"on":"none"},
         "audio":{"on":"none","route":"picture"},"ended":null}
        """
        await coordinator.closeApp(connectionId: id, appId: "steamBigPicture", appName: "Steam Big Picture")
        XCTAssertNil(coordinator.snapshots[id]?.stillRunningAppName)
        XCTAssertEqual(coordinator.snapshots[id]?.closingAppId, "steamBigPicture")

        let timedOut = ScreenStateResponse(epoch: 12, apps: [
            ScreenApp(id: "desktop", kind: .desktop, name: "Desktop", running: true, closing: false),
            ScreenApp(id: "steamBigPicture", kind: .steamBigPicture, name: "Steam Big Picture", running: true, closing: false)
        ])
        await coordinator.applyState(timedOut, for: id)
        XCTAssertEqual(coordinator.snapshots[id]?.stillRunningAppId, "steamBigPicture")
        coordinator.maintenanceTick(now: Date().addingTimeInterval(3.5))
        XCTAssertEqual(coordinator.snapshots[id]?.stillRunningAppName, "Steam Big Picture")
        coordinator.dismissStillRunning(connectionId: id)
        XCTAssertNil(coordinator.snapshots[id]?.stillRunningAppName)
    }

    func testQuitFlushAwaitsPostAndRevokedGrantPersistsFalseWhileVisibleThisRun() async throws {
        let (sat, manager, id, cleanup) = try await makeLiveEnvironment()
        defer { cleanup() }
        let coordinator = makeCoordinator(wifi: manager)
        coordinator.start()
        defer { coordinator.stop() }

        let viewer = try XCTUnwrap(coordinator.ensureViewer())
        await coordinator.applyState(makeSelfVideoState(epoch: 13, streamId: 95, viewerTag: viewer.tagHex), for: id)
        XCTAssertTrue(coordinator.hasActiveScreenToFlushOnQuit)

        let beforeQuit = sat.screenPosts.count
        await coordinator.flushStopForQuit()
        XCTAssertEqual(sat.screenPosts.count, beforeQuit + 1)
        XCTAssertEqual(sat.screenPosts.last?["video"] as? String, "none")

        XCTAssertTrue(coordinator.sessionVisiblePlayIds.contains(id))
        sat.allowScreen = false
        await coordinator.refresh(connectionId: id)
        XCTAssertEqual(manager.store.screenGrant(for: id)?.granted, false)
        XCTAssertTrue(coordinator.sessionVisiblePlayIds.contains(id))
    }

    func testUnknownTarget404EvictsDeadCastTargetFromSnapshot() async throws {
        let (sat, manager, id, cleanup) = try await makeLiveEnvironment()
        defer { cleanup() }
        let coordinator = makeCoordinator(wifi: manager)
        coordinator.start()
        defer { coordinator.stop() }

        var snap = coordinator.snapshots[id] ?? PcScreenSnapshot(connectionId: id)
        snap.targets = [
            ScreenTarget(id: "cast:dead", kind: "cast", name: "Old TV"),
            ScreenTarget(id: "cast:live", kind: "cast", name: "Living room TV")
        ]
        coordinator.snapshots[id] = snap
        sat.forcedScreenPostError = (404, "unknownTarget")

        await coordinator.showOnCast(connectionId: id, targetId: "cast:dead")
        XCTAssertEqual(coordinator.snapshots[id]?.targets.map(\.id), ["cast:live"])
    }

    // MARK: - Helpers

    private func makeCoordinator(
        wifi: WifiConnectionManager,
        hostBridge: (any ScreenHostBridge)? = nil,
        nowPlaying: any ScreenNowPlayingGateway = SpyNowPlaying()
    ) -> ScreenCoordinator {
        ScreenCoordinator(
            wifi: wifi,
            hostBridge: hostBridge,
            displayWake: ScreenDisplayWakeController(inhibitor: NoopWakeInhibitor()),
            nowPlaying: nowPlaying,
            ticker: ManualTicker(),
            audioPlayerFactory: { channels in
                ScreenAudioPlayer(channels: channels, outputFactory: { _ in nil }, routeMonitor: StubRouteMonitor())
            }
        )
    }

    private func makeSelfVideoState(epoch: UInt32, streamId: UInt32, viewerTag: String) -> ScreenStateResponse {
        ScreenStateResponse(
            epoch: epoch,
            apps: [ScreenApp(id: "desktop", kind: .desktop, name: "Desktop", running: true, closing: false)],
            app: ScreenCurrentApp(id: "desktop", state: .running),
            video: .selfDevice,
            audio: ScreenAudioState(on: .selfDevice, route: .picture),
            stream: ScreenStreamOffer(
                id: streamId,
                port: 9880,
                salt: "00112233445566778899aabbccddeeff",
                viewerTag: viewerTag,
                aead: .aes256gcm,
                video: ScreenVideoStreamSpec(codec: .h264, width: 1280, height: 720, fps: 60),
                audio: nil
            )
        )
    }

    private func makeSoundAloneNoPictureState(epoch: UInt32, streamId: UInt32, viewerTag: String) -> ScreenStateResponse {
        ScreenStateResponse(
            epoch: epoch,
            apps: [ScreenApp(id: "desktop", kind: .desktop, name: "Desktop", running: true, closing: false)],
            app: ScreenCurrentApp(id: "desktop", state: .running),
            video: .none,
            audio: ScreenAudioState(on: .selfDevice, route: .device),
            stream: ScreenStreamOffer(
                id: streamId,
                port: 9880,
                salt: "00112233445566778899aabbccddeeff",
                viewerTag: viewerTag,
                aead: .aes256gcm,
                video: nil,
                audio: ScreenAudioStreamSpec(codec: "opus", channels: 2, sampleRate: 48000, frameUs: 5000)
            )
        )
    }

    private func makeDisconnectedEnvironment() throws -> (FakeSatellite, WifiConnectionManager, WifiConnection, () -> Void) {
        let sat = try FakeSatellite()
        let ports = try sat.start()
        try sat.requireHTTPSTransport()
        sat.allowScreen = true
        let suite = "ScreenCoordinatorRegression.Links.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let store = ConnectionStore(defaults: defaults, keyStore: InMemoryKeyStore())
        let manager = WifiConnectionManager(store: store)
        let server = DiscoveredServer(
            name: "Desk PC",
            ip: "127.0.0.1",
            udpPort: Int(ports.udp),
            pairPort: Int(ports.rest),
            httpPort: Int(ports.rest),
            machineId: sat.machineId
        )
        let id = WifiConnection.idFor(server)
        let keyHex = FakeSatelliteRandom.hex(32)
        sat.pairingKeyHex = keyHex
        store.setSharedKey(keyHex, for: id)
        store.remember(server)
        store.markScreenGranted(for: id)
        let conn = WifiConnection(id: id, server: server, tickIntervalNs: .max)
        manager.register(conn)
        return (sat, manager, conn, {
            sat.stop()
            defaults.removePersistentDomain(forName: suite)
        })
    }

    private func makeLiveEnvironment() async throws -> (FakeSatellite, WifiConnectionManager, String, () -> Void) {
        let sat = try FakeSatellite()
        let ports = try sat.start()
        try sat.requireHTTPSTransport()
        sat.allowScreen = true

        let suite = "ScreenCoordinatorRegression.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let store = ConnectionStore(defaults: defaults, keyStore: InMemoryKeyStore())
        let manager = WifiConnectionManager(store: store)
        let server = DiscoveredServer(
            name: "Desk PC",
            ip: "127.0.0.1",
            udpPort: Int(ports.udp),
            pairPort: Int(ports.rest),
            httpPort: Int(ports.rest),
            machineId: sat.machineId
        )
        let id = WifiConnection.idFor(server)
        let keyHex = FakeSatelliteRandom.hex(32)
        sat.pairingKeyHex = keyHex
        store.setSharedKey(keyHex, for: id)
        manager.connect(to: server, intent: .userInitiated)
        let deadline = Date().addingTimeInterval(5.0)
        while manager.connections[id]?.state != .live, Date() < deadline {
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTAssertEqual(manager.connections[id]?.state, .live)
        return (sat, manager, id, {
            sat.stop()
            defaults.removePersistentDomain(forName: suite)
        })
    }
}
