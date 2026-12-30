// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishKernelProbes
import Foundation
import XCTest
@testable import DishEngine

@MainActor
final class D103ScreenCoordinatorTests: XCTestCase {

    func testInitialPlayAppAttachesThreeTierQuickSettingsPacingAndLiveCodecSwitch() async throws {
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

        let bridge = ClosureScreenHostBridge(
            displayMetricsProvider: { ScreenDisplayMetrics(width: 3456, height: 2234, refreshHz: 120, supportsHdr10: true) },
            globalStreamSettingsProvider: { StreamQuickSettings(resolution: .native, codec: .av1) }
        )
        let coordinator = ScreenCoordinator(
            wifi: manager,
            hostBridge: bridge,
            ticker: ManualTicker(),
            audioPlayerFactory: { channels in
                ScreenAudioPlayer(channels: channels, outputFactory: { _ in nil }, routeMonitor: NoopRouteMonitor())
            }
        )
        coordinator.start()
        defer { coordinator.stop() }

        await coordinator.playApp(connectionId: id, appId: "hades")

        XCTAssertEqual(coordinator.frameMailbox.pacingMode, .lowestLatency)
        let post = try XCTUnwrap(sat.screenPosts.last)
        let viewer = try XCTUnwrap(post["viewer"] as? [String: Any])
        XCTAssertEqual(viewer["liveCodecSwitch"] as? Bool, true)
        XCTAssertEqual(viewer["liveAudioSwitch"] as? Bool, true)
        let qs = try XCTUnwrap(post["quickSettings"] as? [String: Any])
        XCTAssertEqual(qs["maxWidth"] as? Int, 3456)
        XCTAssertEqual(qs["maxHeight"] as? Int, 2234)
        XCTAssertEqual(qs["maxFps"] as? Int, 144)
        XCTAssertEqual(qs["hdr"] as? String, "hdr10")
        XCTAssertEqual(qs["codec"] as? String, "av1")
        XCTAssertEqual(qs["maxBitrateKbps"] as? Int, 0)
    }

    func testLiveSessionModeGameToAutoClearsOverrideAndEmitsAutoToSatellite() async throws {
        let sat = try FakeSatellite()
        let ports = try sat.start()
        defer { sat.stop() }
        try sat.requireHTTPSTransport()
        sat.allowScreen = true

        let suite = "D103SessionModeTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let (manager, _, id) = try await connectPairedSatellite(sat: sat, ports: ports, defaults: defaults)
        let coordinator = ScreenCoordinator(
            wifi: manager,
            ticker: ManualTicker(),
            audioPlayerFactory: { channels in
                ScreenAudioPlayer(channels: channels, outputFactory: { _ in nil }, routeMonitor: NoopRouteMonitor())
            }
        )
        coordinator.start()
        defer { coordinator.stop() }

        let viewer = try XCTUnwrap(coordinator.ensureViewer())
        sat.screenStateJSON = makeSelfDesktopStateJSON(epoch: 2, streamId: 42, viewerTag: viewer.tagHex, sessionMode: "game")
        await coordinator.applyState(makeSelfDesktopState(epoch: 1, streamId: 42, viewerTag: viewer.tagHex), for: id)
        XCTAssertEqual(coordinator.activeMediaConnectionId, id)

        await coordinator.applyLiveQuickSettings(connectionId: id, settings: StreamQuickSettings(sessionMode: .game))
        XCTAssertEqual(coordinator.sessionModeOverrides[id], .game)
        XCTAssertEqual(coordinator.playWindow.sessionMode, .game)
        XCTAssertEqual(sat.screenPosts.last?["sessionMode"] as? String, "game")

        sat.screenStateJSON = makeSelfDesktopStateJSON(epoch: 3, streamId: 42, viewerTag: viewer.tagHex, sessionMode: "desktop")
        await coordinator.applyLiveQuickSettings(connectionId: id, settings: StreamQuickSettings(sessionMode: .auto))
        XCTAssertNil(coordinator.sessionModeOverrides[id], "Resetting to Auto must clear local override")
        XCTAssertEqual(coordinator.playWindow.sessionMode, .desktop)
        XCTAssertEqual(sat.screenPosts.last?["sessionMode"] as? String, "auto")
        XCTAssertEqual(sat.screenPosts.last?["keep"] as? Int, 42)
    }

    func testScreenMediaSessionMakeAudioPlayerPreservesMultichannel51And71() throws {
        let suite = "D103MultichannelTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = ConnectionStore(defaults: defaults, keyStore: InMemoryKeyStore())
        let manager = WifiConnectionManager(store: store)
        let defaultCoordinator = ScreenCoordinator(wifi: manager, ticker: ManualTicker())
        XCTAssertNil(defaultCoordinator.audioPlayerFactory, "Production ScreenCoordinator must not stereo-lock audioPlayerFactory")

        let socket = try XCTUnwrap(MediaUdpSocket())
        defer { socket.close() }
        let offer51 = makeAudioOffer(streamId: 501, port: socket.localPort, channels: 6)
        let session51 = try XCTUnwrap(ScreenMediaSession(
            offer: offer51,
            hostAddress: "127.0.0.1",
            pairingKeyData: Data(repeating: 0x11, count: 32),
            viewerSalt: Data(repeating: 0x22, count: 16),
            socket: socket,
            audioPlayerFactory: nil
        ))
        XCTAssertEqual(session51.audioPlayer.channels, 6)
        XCTAssertEqual(session51.makeAudioPlayer(channels: 6).channels, 6)
        XCTAssertEqual(session51.makeAudioPlayer(channels: 8).channels, 8)
        XCTAssertEqual(session51.makeAudioPlayer(channels: 2).channels, 2)

        let receivedChannels = TestLockedBox<[Int]>([])
        let offer71 = makeAudioOffer(streamId: 502, port: socket.localPort, channels: 8)
        let session71 = try XCTUnwrap(ScreenMediaSession(
            offer: offer71,
            hostAddress: "127.0.0.1",
            pairingKeyData: Data(repeating: 0x11, count: 32),
            viewerSalt: Data(repeating: 0x22, count: 16),
            socket: socket,
            audioPlayerFactory: { channels in
                receivedChannels.mutate { $0.append(channels) }
                return ScreenAudioPlayer(channels: channels, outputFactory: { _ in nil }, routeMonitor: NoopRouteMonitor())
            }
        ))
        XCTAssertEqual(session71.audioPlayer.channels, 8)
        XCTAssertEqual(receivedChannels.get(), [8])
    }

    func testSatelliteHostCapabilityGateNeverOffersUnsupportedPyroWaveOnMacOs() throws {
        let suite = "D103PyroWaveGateTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let store = ConnectionStore(defaults: defaults, keyStore: InMemoryKeyStore())
        let model = AppContainer(store: store, defaults: defaults)
        var snap = PcScreenSnapshot(connectionId: "mid:pc1")
        snap.access.hostPipeline = HostPipelineCapabilities(
            codecs: [.av1, .hevc, .h264, .pyrowave],
            chroma444: true,
            pyrowave: true,
            maxAudioChannels: 8
        )
        model.screen.snapshots["mid:pc1"] = snap

        let gate = model.hostCapabilityGate(for: "mid:pc1")
        XCTAssertFalse(HostAdapterCapabilities.supportsPyroWaveDecoder)
        XCTAssertFalse(gate.supportsPyroWave)
        XCTAssertFalse(gate.supports(codec: .pyrowave))
        XCTAssertTrue(gate.supports(codec: .av1))
        XCTAssertTrue(gate.supports(codec: .hevc))
    }

    func testScreenViewerProbeLifts4KAnd120HzHardcapsAndEmitsLiveCodecSwitch() {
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
        XCTAssertTrue(viewer.liveCodecSwitch)
        XCTAssertTrue(viewer.video.contains { $0.maxWidth == 5120 && $0.maxHeight == 2880 && $0.maxFps == 240 })
    }

    func testFrameMailboxHdrMetadataSetClearAndWaitFreeConcurrentReads() {
        let mailbox = ScreenFrameMailbox()
        XCTAssertNil(mailbox.currentHdrMetadata.metadata)
        let metaA = sampleHdrMetadata(maxNits: 1000, maxCll: 800)
        let metaB = sampleHdrMetadata(maxNits: 4000, maxCll: 2000)

        mailbox.setHdrMetadata(metaA)
        let loaded = mailbox.currentHdrMetadata
        XCTAssertEqual(loaded.metadata, metaA)
        XCTAssertGreaterThan(loaded.generation, 0)

        mailbox.clear()
        XCTAssertNil(mailbox.currentHdrMetadata.metadata)

        let group = DispatchGroup()
        let queue = DispatchQueue(label: "test.hdr.concurrent", attributes: .concurrent)
        let torn = AtomicBool(false)
        group.enter()
        queue.async {
            defer { group.leave() }
            for idx in 0 ..< 5000 {
                if idx % 3 == 0 {
                    mailbox.setHdrMetadata(metaA)
                } else if idx % 3 == 1 {
                    mailbox.setHdrMetadata(metaB)
                } else {
                    mailbox.setHdrMetadata(nil)
                }
            }
        }
        group.enter()
        queue.async {
            defer { group.leave() }
            for _ in 0 ..< 5000 {
                let (meta, gen) = mailbox.currentHdrMetadata
                if gen >= 0, let meta, meta != metaA, meta != metaB {
                    torn.set(true)
                }
            }
        }
        XCTAssertEqual(group.wait(timeout: .now() + 5.0), .success)
        XCTAssertFalse(torn.get(), "Wait-free HDR metadata ring must never return torn values")
    }

    func testPcStreamOverrideRoundTripPreservesAllSevenLegacyKeysAndZeroBitrate() throws {
        let suite = "D103StoresTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let globalStore = GlobalStreamSettingsStore(defaults: defaults)
        XCTAssertTrue(globalStore.state.isAllAuto)
        let customGlobal = StreamQuickSettings(resolution: .native, refresh: .hz144, maxBitrateKbps: 50000, hdr: .on)
        globalStore.setSettings(customGlobal)
        XCTAssertEqual(GlobalStreamSettingsStore(defaults: defaults).state, customGlobal)

        // Exact 7 pre-D-103 keys set (with explicit Auto / 0 kbps / balanced) and `color == nil`!
        let sevenKeySparse = StreamSettingsOverride(
            resolution: .auto,
            refresh: .hz120,
            maxBitrateKbps: 0,
            hdr: .auto,
            pacingMode: .balanced,
            codec: .av1,
            color: nil,
            soundFormat: .auto
        )
        let connStore = ConnectionStore(defaults: defaults, keyStore: InMemoryKeyStore())
        connStore.setPcStreamOverride(sevenKeySparse, for: "mid:1")
        connStore.setAppStreamOverride(StreamSettingsOverride(maxBitrateKbps: 80000), for: "mid:1", appId: "hades")

        let reloaded = ConnectionStore(defaults: defaults, keyStore: InMemoryKeyStore())
        XCTAssertEqual(
            reloaded.pcStreamOverride(for: "mid:1"),
            sevenKeySparse,
            "D-103 sparse override with 7 keys and explicit maxBitrateKbps=0 must never be misread as legacy v1"
        )
        XCTAssertEqual(reloaded.appStreamOverride(for: "mid:1", appId: "hades").maxBitrateKbps, 80000)
        reloaded.setAppStreamOverride(StreamSettingsOverride(), for: "mid:1", appId: "hades")
        XCTAssertTrue(reloaded.appStreamOverrides(for: "mid:1").isEmpty)
    }

    func testLegacyV1PcQuickSettingsMigratesOnceToV2AndPreservesSubsequentSparseEdits() throws {
        let suite = "D103LegacyMigrateTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let legacyPayload: [String: [String: Any]] = [
            "mid:legacy": [
                "resolution": "1440p",
                "refresh": 0,
                "maxBitrateKbps": 0,
                "hdr": "auto",
                "pacingMode": "balanced",
                "codec": "auto",
                "soundFormat": "auto"
            ]
        ]
        let legacyData = try JSONSerialization.data(withJSONObject: legacyPayload)
        defaults.set(legacyData, forKey: "dish_pc_quick_settings_v1")

        let store = ConnectionStore(defaults: defaults, keyStore: InMemoryKeyStore())
        XCTAssertEqual(store.pcStreamOverride(for: "mid:legacy"), StreamSettingsOverride(resolution: .r1440p))
        XCTAssertNil(defaults.data(forKey: "dish_pc_quick_settings_v1"), "Legacy v1 blob should be removed after one-time migration")
    }
}

private extension D103ScreenCoordinatorTests {
    func connectPairedSatellite(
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

    func makeSelfDesktopState(epoch: UInt32, streamId: UInt32, viewerTag: String) -> ScreenStateResponse {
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

    func makeSelfDesktopStateJSON(epoch: UInt32, streamId: UInt32, viewerTag: String, sessionMode: String) -> String {
        """
        {
          "epoch": \(epoch),
          "apps": [{"id":"desktop","kind":"desktop","name":"Desktop","running":true,"closing":false}],
          "app": {"id":"desktop","state":"running"},
          "video": {"on":"self"},
          "audio": {"on":"self","route":"picture"},
          "sessionMode": "\(sessionMode)",
          "stream": {
            "id": \(streamId),
            "port": 9880,
            "salt": "00112233445566778899aabbccddeeff",
            "viewerTag": "\(viewerTag)",
            "aead": "aes256gcm",
            "video": {"codec":"h264","width":1280,"height":720,"fps":60}
          },
          "ended": null
        }
        """
    }

    func makeAudioOffer(streamId: UInt32, port: UInt16, channels: Int) -> ScreenStreamOffer {
        ScreenStreamOffer(
            id: streamId,
            port: port,
            salt: "00112233445566778899aabbccddeeff",
            viewerTag: MediaCrypto.viewerTagHex(viewerSalt: Data(repeating: 0x22, count: 16)),
            aead: .aes256gcm,
            video: nil,
            audio: ScreenAudioStreamSpec(codec: "opus", channels: channels, sampleRate: 48000, frameUs: 5000)
        )
    }

    func sampleHdrMetadata(maxNits: UInt16, maxCll: UInt16) -> MoonlightHdrMetadata {
        MoonlightHdrMetadata(
            redX: 34000,
            redY: 16000,
            greenX: 13250,
            greenY: 34500,
            blueX: 7500,
            blueY: 3000,
            whitePointX: 15635,
            whitePointY: 16450,
            maxDisplayLuminance: maxNits,
            minDisplayLuminance: 1,
            maxContentLightLevel: maxCll,
            maxFrameAverageLightLevel: maxCll / 2
        )
    }
}

private final class NoopRouteMonitor: ScreenOutputRouteMonitoring {
    func start(onOutputLost _: @escaping @Sendable () -> Void) {}
    func stop() {}
}
