// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.
//
// Tests for `ScreenDisplayWakeController`, `ScreenNowPlaying`, and `ScreenCoordinator`.

import DishCore
import DishKernelProbes
import Foundation
import XCTest
@testable import DishEngine

private final class RecordingWakeInhibitor: WakeInhibitor {
    private(set) var held: KeepAwakeReach = .none
    private(set) var holdReasons: [String] = []

    func hold(_ reach: KeepAwakeReach, reason: String) {
        held = reach
        holdReasons.append(reason)
    }

    func release() {
        held = .none
    }
}

@MainActor
private final class RecordingNowPlaying: ScreenNowPlayingGateway {
    private(set) var states: [ScreenNowPlayingState] = []
    var lastPlay: (@MainActor () -> Void)?
    var lastPause: (@MainActor () -> Void)?

    func update(
        state: ScreenNowPlayingState,
        onPlay: @escaping @MainActor () -> Void,
        onPause: @escaping @MainActor () -> Void
    ) {
        states.append(state)
        lastPlay = onPlay
        lastPause = onPause
    }
}

@MainActor
final class ScreenCoordinatorTests: XCTestCase {

    func testDisplayWakeControllerHoldsOnlyWhenVisibleChangingAndLapsesAfterTenMinutes() {
        let inhibitor = RecordingWakeInhibitor()
        var clock = Date(timeIntervalSince1970: 1000)
        let controller = ScreenDisplayWakeController(inhibitor: inhibitor, now: { clock })

        controller.setReceivingPicture(true)
        XCTAssertFalse(controller.isHoldingDisplayAwake)

        controller.setWindowState(visible: true, miniaturized: false)
        XCTAssertTrue(controller.isHoldingDisplayAwake)

        controller.setWindowState(visible: true, miniaturized: true)
        XCTAssertFalse(controller.isHoldingDisplayAwake)

        controller.setWindowState(visible: true, miniaturized: false)
        XCTAssertTrue(controller.isHoldingDisplayAwake)

        clock = clock.addingTimeInterval(ScreenMediaConstants.stillPictureWakeLapseSeconds + 1)
        controller.evaluate()
        XCTAssertFalse(controller.isHoldingDisplayAwake)

        controller.noteFrameChanged()
        XCTAssertTrue(controller.isHoldingDisplayAwake)
    }

    func testCoordinatorCleansOrphanedSelfViewingAndEnforcesNowPlayingRules() async throws {
        let sat = try FakeSatellite()
        let ports = try sat.start()
        defer { sat.stop() }
        try sat.requireHTTPSTransport()
        sat.allowScreen = true

        let suite = "ScreenCoordinatorTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let (manager, id) = try await connectPairedSatellite(sat: sat, ports: ports, defaults: defaults)
        let nowPlaying = RecordingNowPlaying()
        let coordinator = ScreenCoordinator(
            wifi: manager,
            hostBridge: ClosureScreenHostBridge(nowPlayingTitleProvider: { "PC sound" }),
            displayWake: ScreenDisplayWakeController(inhibitor: RecordingWakeInhibitor()),
            nowPlaying: nowPlaying,
            ticker: ManualTicker(),
            audioPlayerFactory: { channels in
                ScreenAudioPlayer(channels: channels, outputFactory: { _ in nil }, routeMonitor: DummyRouteMonitor())
            }
        )
        coordinator.start()
        defer { coordinator.stop() }

        try await verifyOrphanCleanup(sat: sat, coordinator: coordinator, id: id)
        try await verifyBackgroundSoundNowPlaying(sat: sat, coordinator: coordinator, nowPlaying: nowPlaying, id: id)
    }

    private func connectPairedSatellite(
        sat: FakeSatellite,
        ports: FakeSatellite.Ports,
        defaults: UserDefaults
    ) async throws -> (WifiConnectionManager, String) {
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
        return (manager, id)
    }

    private func verifyOrphanCleanup(sat: FakeSatellite, coordinator: ScreenCoordinator, id: String) async throws {
        sat.screenStateJSON = """
        {"epoch":9,
         "apps":[{"id":"desktop","kind":"desktop","name":"Desktop","running":true}],
         "app":{"id":"desktop","state":"running"},
         "video":{"on":"self"},
         "audio":{"on":"self","route":"picture"},
         "stream":{
           "id":42,"port":9880,
           "salt":"00112233445566778899aabbccddeeff",
           "viewerTag":"deadbeefdeadbeef",
           "aead":"aes256gcm","reportEveryFrames":1,"maxFrameBytes":4194304
         },
         "ended":null}
        """
        await coordinator.refresh(connectionId: id)
        let deadline = Date().addingTimeInterval(3.0)
        while sat.screenPosts.isEmpty, Date() < deadline {
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTAssertEqual(sat.screenPosts.first?["video"] as? String, "none")
        XCTAssertNil(sat.screenPosts.first?["audio"], "route=picture clears video alone")
    }

    private func verifyBackgroundSoundNowPlaying(
        sat: FakeSatellite,
        coordinator: ScreenCoordinator,
        nowPlaying: RecordingNowPlaying,
        id: String
    ) async throws {
        let viewer = try XCTUnwrap(coordinator.ensureViewer())
        sat.screenStateJSON = """
        {"epoch":12,
         "apps":[{"id":"desktop","kind":"desktop","name":"Desktop","running":true}],
         "app":{"id":"desktop","state":"running"},
         "video":{"on":"cast","target":"cast:1","name":"Living room TV","sentBy":"self"},
         "audio":{"on":"self","route":"device"},
         "stream":{
           "id":77,"port":9880,
           "salt":"00112233445566778899aabbccddeeff",
           "viewerTag":"\(viewer.tagHex)",
           "aead":"aes256gcm",
           "audio":{"codec":"opus","channels":2,"sampleRate":48000,"frameUs":5000},
           "reportEveryFrames":1,"maxFrameBytes":4194304
         },
         "ended":null}
        """
        await coordinator.refresh(connectionId: id)
        XCTAssertTrue(coordinator.menuBarSound.isHoldingSoundAlone)
        XCTAssertEqual(coordinator.menuBarSound.pcName, "Desk PC")
        XCTAssertEqual(nowPlaying.states.last, .playing(title: "PC sound"))

        let beforeCount = sat.screenPosts.count
        nowPlaying.lastPause?()
        let deadline = Date().addingTimeInterval(3.0)
        while sat.screenPosts.count == beforeCount, Date() < deadline {
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTAssertEqual(sat.screenPosts.last?["audio"] as? String, "none")
        XCTAssertNil(sat.screenPosts.last?["video"])
    }
}

private final class DummyRouteMonitor: ScreenOutputRouteMonitoring {
    func start(onOutputLost _: @escaping @Sendable () -> Void) {}
    func stop() {}
}
