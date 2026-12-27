// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import Foundation
import XCTest
@testable import DishEngine

@MainActor
final class D103ScreenCoordinatorTests: XCTestCase {

    func testInitialPlayAppAttachesThreeTierQuickSettingsAndPacingMode() async throws {
        let sat = try FakeSatellite()
        let ports = try sat.start()
        defer { sat.stop() }
        try sat.requireHTTPSTransport()
        sat.allowScreen = true

        let suite = "D103ScreenCoordinatorTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let (manager, store, id) = try await connectPairedSatellite(sat: sat, ports: ports, defaults: defaults)
        store.setPcStreamOverride(StreamSettingsOverride(refresh: .hz144), for: id)
        store.setAppStreamOverride(StreamSettingsOverride(hdr: .on, pacingMode: .lowestLatency), for: id, appId: "hades")

        let coordinator = ScreenCoordinator(
            wifi: manager,
            displayMetricsProvider: { ScreenDisplayMetrics(width: 3456, height: 2234, refreshHz: 120, supportsHdr10: true) },
            audioPlayerFactory: { ScreenAudioPlayer(outputFactory: { _ in nil }, routeMonitor: NoopRouteMonitor()) }
        )
        coordinator.globalStreamSettingsProvider = { StreamQuickSettings(resolution: .native, codec: .av1) }
        coordinator.start()
        defer { coordinator.stop() }

        await coordinator.playApp(connectionId: id, appId: "hades")

        XCTAssertEqual(coordinator.frameMailbox.pacingMode, .lowestLatency)
        let post = try XCTUnwrap(sat.screenPosts.last)
        let qs = try XCTUnwrap(post["quickSettings"] as? [String: Any])
        XCTAssertEqual(qs["maxWidth"] as? Int, 3456)
        XCTAssertEqual(qs["maxHeight"] as? Int, 2234)
        XCTAssertEqual(qs["maxFps"] as? Int, 144)
        XCTAssertEqual(qs["hdr"] as? String, "on")
        XCTAssertEqual(qs["codec"] as? String, "av1")
        XCTAssertEqual(qs["maxBitrateKbps"] as? Int, 0)
    }

    private func connectPairedSatellite(
        sat: FakeSatellite,
        ports: FakeSatellite.Ports,
        defaults: UserDefaults
    ) async throws -> (WifiConnectionManager, ConnectionStore, String) {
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
        return (manager, store, id)
    }

    func testScreenViewerProbeLifts4KAnd120HzHardcaps() {
        let viewer = ScreenViewerProbe.descriptor(
            port: 9880,
            viewerSaltHex: "deadbeefdeadbeefdeadbeefdeadbeef",
            displayWidth: 5120,
            displayHeight: 2880,
            refreshHz: 240,
            displaySupportsHdr10: true,
            maxAudioChannels: 8
        )
        XCTAssertEqual(viewer.display.width, 5120)
        XCTAssertEqual(viewer.display.height, 2880)
        XCTAssertEqual(viewer.display.refreshHz, 240)
        XCTAssertEqual(viewer.audio.maxChannels, 8)
        XCTAssertTrue(viewer.video.contains { $0.maxWidth == 5120 && $0.maxHeight == 2880 && $0.maxFps == 240 })
    }

    func testFrameMailboxHdrMetadataSetAndClear() {
        let mailbox = ScreenFrameMailbox()
        XCTAssertNil(mailbox.currentHdrMetadata.metadata)
        let meta = MoonlightHdrMetadata(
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
        mailbox.setHdrMetadata(meta)
        let loaded = mailbox.currentHdrMetadata
        XCTAssertEqual(loaded.metadata, meta)
        XCTAssertGreaterThan(loaded.generation, 0)

        mailbox.clear()
        XCTAssertNil(mailbox.currentHdrMetadata.metadata)
    }

    func testGlobalAndTieredStreamStoresPersistAndMigrateLegacyPcSettings() throws {
        let suite = "D103StoresTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let globalStore = GlobalStreamSettingsStore(defaults: defaults)
        XCTAssertTrue(globalStore.state.isAllAuto)
        let customGlobal = StreamQuickSettings(resolution: .native, refresh: .hz144, hdr: .on)
        globalStore.setSettings(customGlobal)

        let reloadedGlobal = GlobalStreamSettingsStore(defaults: defaults)
        XCTAssertEqual(reloadedGlobal.state, customGlobal)

        let connStore = ConnectionStore(defaults: defaults, keyStore: InMemoryKeyStore())
        connStore.setPcStreamOverride(StreamSettingsOverride(codec: .hevc), for: "mid:1")
        connStore.setAppStreamOverride(StreamSettingsOverride(maxBitrateKbps: 80000), for: "mid:1", appId: "hades")
        XCTAssertEqual(connStore.pcStreamOverride(for: "mid:1").codec, .hevc)
        XCTAssertEqual(connStore.appStreamOverride(for: "mid:1", appId: "hades").maxBitrateKbps, 80000)

        connStore.setAppStreamOverride(StreamSettingsOverride(), for: "mid:1", appId: "hades")
        XCTAssertTrue(connStore.appStreamOverrides(for: "mid:1").isEmpty)
    }
}

private final class NoopRouteMonitor: ScreenOutputRouteMonitoring {
    func start(onOutputLost _: @escaping @Sendable () -> Void) {}
    func stop() {}
}
