// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.
//
// MAC-P0-1 & M-06 regression tests: ActivePlaySession cross-protocol ownership,
// Satellite <-> Moonlight handoff preserving Sound-Alone, sleep/quit Moonlight
// teardown, Moonlight local mute isolation, and 5 s sustained congestion hysteresis.

import DishCore
import DishKernelProbes
import Foundation
import XCTest
@testable import DishEngine

@MainActor
final class ScreenCoordinatorCrossProtocolTests: XCTestCase {

    func testSatelliteToMoonlightHandoffClearsSatelliteVideoAndPreservesSoundAlone() async throws {
        let sat = try FakeSatellite()
        let ports = try sat.start()
        defer { sat.stop() }
        try sat.requireHTTPSTransport()
        sat.allowScreen = true

        let suite = "CrossProtocolSatToMl.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let (manager, id) = try await connectFakeSatellite(sat: sat, ports: ports, defaults: defaults)
        let coordinator = makeTestCoordinator(wifi: manager)
        coordinator.start()
        defer { coordinator.stop() }

        let viewer = try XCTUnwrap(coordinator.ensureViewer())
        await coordinator.applyState(makeSelfVideoAndDeviceAudioState(viewerTagHex: viewer.tagHex), for: id)
        XCTAssertEqual(coordinator.activePlaySession, .satellite(connectionId: id))

        let mlContext = MoonlightPlayContext(
            hostId: "moonlight:apollo-1",
            pcName: "Apollo",
            appId: "1",
            appName: "Hades II",
            isDesktop: false,
            switchableApps: [],
            quickSettings: StreamQuickSettings()
        )
        await coordinator.prepareForMoonlightPlay(hostId: mlContext.hostId)
        XCTAssertEqual(sat.screenPosts.last?["video"] as? String, "none", "Sat->ML must clear Satellite video")
        XCTAssertNil(sat.screenPosts.last?["audio"], "Sound-Alone on Satellite must be preserved")

        coordinator.openMoonlightPlayWindow(mlContext)
        XCTAssertEqual(coordinator.activePlaySession, .moonlight(mlContext))
        XCTAssertEqual(coordinator.playWindow.connectionId, mlContext.hostId)
        XCTAssertTrue(coordinator.playWindow.isMoonlight)
    }

    private func connectFakeSatellite(
        sat: FakeSatellite,
        ports: FakeSatellite.Ports,
        defaults: UserDefaults
    ) async throws -> (WifiConnectionManager, String) {
        let store = ConnectionStore(defaults: defaults, keyStore: InMemoryKeyStore())
        let manager = WifiConnectionManager(store: store)
        let server = DiscoveredServer(
            name: "Den",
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
        try await waitUntil { manager.connections[id]?.state == .live }
        return (manager, id)
    }

    private func makeTestCoordinator(wifi: WifiConnectionManager) -> ScreenCoordinator {
        ScreenCoordinator(
            wifi: wifi,
            ticker: ManualTicker(),
            audioPlayerFactory: { channels in
                ScreenAudioPlayer(channels: channels, outputFactory: { _ in nil }, routeMonitor: NoopCrossProtocolRouteMonitor())
            }
        )
    }

    private func makeSelfVideoAndDeviceAudioState(viewerTagHex: String) -> ScreenStateResponse {
        ScreenStateResponse(
            epoch: 5,
            apps: [ScreenApp(id: "desktop", kind: .desktop, name: "Desktop", running: true, closing: false)],
            app: ScreenCurrentApp(id: "desktop", state: .running),
            video: .selfDevice,
            audio: ScreenAudioState(on: .selfDevice, route: .device),
            stream: ScreenStreamOffer(
                id: 55,
                port: 9880,
                salt: String(repeating: "aa", count: 16),
                viewerTag: viewerTagHex,
                aead: .chacha20poly1305,
                video: ScreenVideoStreamSpec(codec: .h264, width: 1920, height: 1080, fps: 60),
                audio: ScreenAudioStreamSpec(codec: "opus", channels: 2, sampleRate: 48000, frameUs: 5000)
            )
        )
    }

    func testSleepAndQuitTeardownStopActiveMoonlightSessionAndPropagateMute() throws {
        let suite = "CrossProtocolSleepQuit.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let store = ConnectionStore(defaults: defaults, keyStore: InMemoryKeyStore())
        let manager = WifiConnectionManager(store: store)
        let bridge = ClosureScreenHostBridge()
        let coordinator = ScreenCoordinator(wifi: manager, hostBridge: bridge, ticker: ManualTicker())

        var stoppedHosts: [String] = []
        var muteEvents: [(String, Bool)] = []
        bridge.onMoonlightStopRequested = { stoppedHosts.append($0) }
        bridge.onMoonlightLocalMuteChanged = { muteEvents.append(($0, $1)) }

        let mlContext = MoonlightPlayContext(
            hostId: "moonlight:loft",
            pcName: "Loft",
            appId: "1",
            appName: "Desktop",
            isDesktop: true,
            switchableApps: [],
            quickSettings: StreamQuickSettings()
        )
        coordinator.openMoonlightPlayWindow(mlContext)
        XCTAssertTrue(coordinator.hasActiveScreenToFlushOnQuit)

        coordinator.setLocalSoundMuted(true)
        XCTAssertEqual(muteEvents.last?.0, "moonlight:loft")
        XCTAssertEqual(muteEvents.last?.1, true)
        XCTAssertTrue(coordinator.playWindow.audioStream.locallyMuted)

        coordinator.handleSystemSleep()
        XCTAssertEqual(coordinator.activePlaySession, .none)
        XCTAssertEqual(stoppedHosts, ["moonlight:loft"])
        XCTAssertFalse(coordinator.playWindow.isOpen)
    }

    func testSustainedCongestionHysteresisRequiresFiveSecondsAndClearsAtThreePercent() throws {
        let suite = "DiagnosticsHysteresis.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let store = ConnectionStore(defaults: defaults, keyStore: InMemoryKeyStore())
        let coordinator = ScreenCoordinator(wifi: WifiConnectionManager(store: store), ticker: ManualTicker())
        let start = Date(timeIntervalSince1970: 1000)

        let spike = ScreenMediaTelemetry(lossPercent: 7.5, hasFirstPicture: true)
        coordinator.evaluateLiveDiagnostics(telemetry: spike, now: start)
        XCTAssertNil(coordinator.playWindow.activeDiagnostic, "Transient spike must not trigger immediately")

        coordinator.evaluateLiveDiagnostics(telemetry: spike, now: start.addingTimeInterval(4.5))
        XCTAssertNil(coordinator.playWindow.activeDiagnostic, "Must wait full 5.0 s hold")

        coordinator.evaluateLiveDiagnostics(telemetry: spike, now: start.addingTimeInterval(5.1))
        XCTAssertEqual(coordinator.playWindow.activeDiagnostic, .congestion)

        let middle = ScreenMediaTelemetry(lossPercent: 4.0, hasFirstPicture: true)
        coordinator.evaluateLiveDiagnostics(telemetry: middle, now: start.addingTimeInterval(6.0))
        XCTAssertEqual(coordinator.playWindow.activeDiagnostic, .congestion, "Hysteresis holds until <= 3%")

        let recovered = ScreenMediaTelemetry(lossPercent: 2.5, hasFirstPicture: true)
        coordinator.evaluateLiveDiagnostics(telemetry: recovered, now: start.addingTimeInterval(7.0))
        XCTAssertNil(coordinator.playWindow.activeDiagnostic)
    }

    private func waitUntil(timeout: TimeInterval = 5.0, condition: @escaping @MainActor () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition(), Date() < deadline {
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTAssertTrue(condition(), "Timed out waiting for condition")
    }
}

private final class NoopCrossProtocolRouteMonitor: ScreenOutputRouteMonitoring {
    func start(onOutputLost _: @escaping @Sendable () -> Void) {}
    func stop() {}
}
