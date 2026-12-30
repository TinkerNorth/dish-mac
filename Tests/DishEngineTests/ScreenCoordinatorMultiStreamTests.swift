// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.
//
// Protocol 8 Multi-Stream & Round-3 Lifecycle integration tests against FakeSatellite:
// MS-MAC-01 (HTTP 201 direct open), MS-MAC-02 (Guest GET /api/screen immunity),
// MS-MAC-03 (GET /api/screen/displays unused physical displays), MS-MAC-04 (omit app
// on attach + 409 conflict banner), MS-MAC-05 (DELETE ?stopApp=false + sound-alone PATCH),
// ERR-WIRE-05 (malformed 2xx JSON DECODE_ERROR), ERR-WIRE-09 (GET /api/screen/streams),
// ERR-WIRE-10 (SCREEN_NOT_GRANTED-only 403 revocation), D-110 isolated Video/Audio Save,
// and APP-EDGE-26..28 Spaces occlusion & display sleep.

import DishCore
import DishKernelProbes
import Foundation
import XCTest
@testable import DishEngine

@MainActor
final class ScreenCoordinatorMultiStreamTests: XCTestCase {

    func testHttp201DirectOpenGuestImmunityOmitAppOnAttachAndDeleteStopAppFalse() async throws {
        let env = try await makeLiveEnvironment()
        defer { env.cleanup() }
        let coordinator = makeCoordinator(wifi: env.manager)
        coordinator.start()
        defer { coordinator.stop() }

        let viewer = try XCTUnwrap(coordinator.ensureViewer())
        env.sat.screenStreamCreateJSON = """
        {"ok":true,"streamId":812,"port":\(env.ports.udp),
         "salt":"00112233445566778899aabbccddeeff","viewerTag":"\(viewer.tagHex)",
         "aead":"aes256gcm","fastPath":1,"audioChannels":6,"capturedChannels":2,
         "stream":{"streamId":812,"displaySourceId":"disp-1","displayKind":"physical",
           "inputPolicy":"gamepad_only","video":{"codec":"hevc","width":1920,"height":1080,"fps":60}}}
        """
        // Guest GET /api/screen returns video:"other" and stream:null — MUST NOT tear down active v8 stream!
        env.sat.screenStateJSON = """
        {"epoch":15,
         "apps":[{"id":"desktop","kind":"desktop","name":"Desktop","running":true}],
         "app":{"id":"desktop","state":"running"},
         "video":{"on":"other"},
         "audio":{"on":"other","route":"picture"},
         "multiStream":{"supported":true,"callerRole":"guest","maxStreams":4,
           "maxVirtualDisplays":2,"activeVirtualDisplays":0,"activeStreamCount":3},
         "stream":null,"ended":null}
        """

        await coordinator.joinMultiStreamAttach(connectionId: env.id, displayId: "disp-1", appId: "hades", hasBoundGamepad: true)

        let post = try XCTUnwrap(env.sat.screenStreamPosts.last)
        XCTAssertNil(post["app"], "MS-MAC-04: attach join must omit app so host active app is never clobbered")
        let source = try XCTUnwrap(post["displaySource"] as? [String: Any])
        XCTAssertEqual(source["mode"] as? String, "attach")
        XCTAssertEqual(source["displayId"] as? String, "disp-1")
        XCTAssertEqual(coordinator.activeV8Streams[env.id]?.streamId, 812)
        XCTAssertEqual(coordinator.activeSession?.streamId, 812, "MS-MAC-01/02: v8 stream opens from 201 and survives Guest GET")
        XCTAssertTrue(coordinator.playWindow.isOpen)
        XCTAssertEqual(coordinator.playWindow.audioStream.capturedChannels, 2, "B-11: Guest capturedChannels survives GET stream:null")
        XCTAssertEqual(coordinator.playWindow.audioStream.channels, 6)
        XCTAssertEqual(coordinator.playWindow.activeViewerCount, 3, "B-11: activeViewerCount uses max across multiStream counts")

        // B-09: PATCH carries sessionMode & fastPath==3 media offer; live audio route pc_only; DELETE ?stopApp=false.
        await coordinator.applyLiveQuickSettings(connectionId: env.id, settings: StreamQuickSettings(sessionMode: .desktop))
        XCTAssertEqual(env.sat.screenStreamPatches.last?.body["sessionMode"] as? String, "desktop")
        await coordinator.setAudioRouteV8(connectionId: env.id, route: .pcOnly)
        let audioPatch = try XCTUnwrap(env.sat.screenStreamPatches.last?.body["audio"] as? [String: Any])
        XCTAssertEqual(audioPatch["route"] as? String, "pc_only")

        await coordinator.leaveStream(connectionId: env.id, keepSoundAlone: false)
        XCTAssertEqual(env.sat.screenStreamDeletes.last?.streamId, 812)
        XCTAssertEqual(env.sat.screenStreamDeletes.last?.stopApp, "false", "MS-MAC-05: Leave must send stopApp=false")
        XCTAssertNil(coordinator.activeV8Streams[env.id])
        XCTAssertFalse(coordinator.playWindow.isOpen)
    }

    func testPrepareJoinPromptQueriesDisplaysAndSurfaces409ConflictWithoutAutoAttach() async throws {
        let env = try await makeLiveEnvironment()
        defer { env.cleanup() }
        let coordinator = makeCoordinator(wifi: env.manager)
        coordinator.start()
        defer { coordinator.stop() }

        env.sat.screenStateJSON = """
        {"epoch":20,"apps":[{"id":"desktop","kind":"desktop","name":"Desktop","running":true}],
         "video":{"on":"other"},"audio":{"on":"other","route":"picture"},
         "multiStream":{"supported":true,"callerRole":"guest","maxStreams":4,"otherActiveVideoStreams":1}}
        """
        env.sat.screenDisplaysJSON = """
        {"displays":[
           {"id":"disp-1","label":"Display 1","kind":"physical","primary":true,
            "width":2560,"height":1440,"refreshHz":120,"attachCount":1},
           {"id":"disp-2","label":"Side Monitor","kind":"physical","primary":false,
            "width":1920,"height":1080,"refreshHz":60,"attachCount":0}
         ],
         "virtualDisplayDriver":{"id":"vdd","installed":false,"versionState":"not_installed","maxDisplays":0},
         "maxVirtualDisplays":0,"activeVirtualDisplays":0}
        """
        await coordinator.refresh(connectionId: env.id)
        let rawPrompt = await coordinator.prepareMultiStreamJoinPrompt(
            connectionId: env.id,
            appId: nil,
            hasBoundGamepad: false
        )
        let prompt = try XCTUnwrap(rawPrompt)
        XCTAssertEqual(env.sat.screenDisplaysGets, 1, "MS-MAC-03: prepareMultiStreamJoinPrompt must fetch GET /api/screen/displays")
        XCTAssertEqual(prompt.unusedPhysicalDisplays.map(\.id), ["disp-2"])
        XCTAssertFalse(prompt.canCreateVirtual)
        XCTAssertEqual(prompt.virtualUnavailableReason, "driver_not_installed")
        XCTAssertFalse(prompt.canTakeOver, "Guest caller cannot take over")

        // 409 conflict surfaces explicit conflict banner with fallbackAttachDisplayId (never silent auto-attach!).
        env.sat.forcedScreenStreamPostError = (
            409,
            #"{"ok":false,"error":"Virtual limit reached","code":"VIRTUAL_DISPLAY_LIMIT_REACHED","fallbackAttachDisplayId":"disp-1"}"#
        )
        await coordinator.joinMultiStreamVirtual(connectionId: env.id, appId: nil)
        XCTAssertEqual(coordinator.multiStreamConflictNotice?.code, ProtocolConstants.virtualDisplayLimitReachedCode)
        XCTAssertEqual(coordinator.multiStreamConflictNotice?.fallbackAttachDisplayId, "disp-1")
        XCTAssertNil(coordinator.activeSession)
    }

    func testForbidden403GranularityRosterEndpointAndMalformed2xxDecodeError() async throws {
        let env = try await makeLiveEnvironment()
        defer { env.cleanup() }
        let coordinator = makeCoordinator(wifi: env.manager)
        coordinator.start()
        defer { coordinator.stop() }
        XCTAssertEqual(env.manager.store.screenGrant(for: env.id)?.granted, true)

        // Role-scoped 403 FORBIDDEN & bare 403 without SCREEN_NOT_GRANTED must NEVER revoke grant (ERR-WIRE-08).
        env.sat.forcedScreenGetError = (403, ProtocolConstants.forbiddenCode, "Admin required")
        await coordinator.refresh(connectionId: env.id)
        XCTAssertEqual(env.manager.store.screenGrant(for: env.id)?.granted, true)
        env.sat.forcedScreenGetError = (403, "", "")
        await coordinator.refresh(connectionId: env.id)
        XCTAssertEqual(env.manager.store.screenGrant(for: env.id)?.granted, true, "B-08: bare 403 must not revoke grant")

        // Explicit 403 SCREEN_NOT_GRANTED revokes persisted grant.
        env.sat.forcedScreenGetError = (403, ProtocolConstants.screenNotGrantedCode, "Screen not granted")
        await coordinator.refresh(connectionId: env.id)
        XCTAssertEqual(env.manager.store.screenGrant(for: env.id)?.granted, false)

        // Restore grant and verify GET /api/screen/streams (ERR-WIRE-09), empty roster clear, & malformed 2xx DECODE_ERROR.
        env.sat.forcedScreenGetError = nil
        env.manager.store.markScreenGranted(for: env.id)
        env.sat.screenStreamsJSON = """
        {"epoch":25,"callerRole":"admin","panicMutedGuests":true,
         "displays":[{"id":"vdd-1","kind":"virtual","label":"Virtual Display 1","friendlyName":"MacBook Virtual"}],
         "streams":[{"streamId":901,"displaySourceId":"disp-1","ownerRole":"admin","deviceName":"MacBook","inputPolicy":"interactive"}]}
        """
        await coordinator.refresh(connectionId: env.id)
        await coordinator.refreshMultiStreamRoster(connectionId: env.id)
        XCTAssertEqual(env.sat.screenStreamsGets, 1)
        XCTAssertEqual(coordinator.snapshots[env.id]?.state?.streams.first?.id, 901)
        XCTAssertEqual(coordinator.snapshots[env.id]?.state?.displays.first?.name, "MacBook Virtual")

        // Empty streams clears stale roster rows (B-11).
        env.sat.screenStreamsJSON = #"{"epoch":26,"callerRole":"admin","panicMutedGuests":false,"streams":[]}"#
        await coordinator.refreshMultiStreamRoster(connectionId: env.id)
        XCTAssertTrue(coordinator.snapshots[env.id]?.state?.streams.isEmpty == true)

        env.sat.screenStreamCreateJSON = "{not valid json"
        let malformed = await coordinator.restGateway.createScreenStream(for: env.id, request: CreateStreamRequest())
        XCTAssertEqual(malformed?.ok, false)
        XCTAssertEqual(malformed?.code, "DECODE_ERROR", "ERR-WIRE-05: malformed 2xx JSON must fail cleanly")
    }

    func testIsolatedVideoAudioSaveAndOcclusionDisplaySleepLifecycle() throws {
        let suite = "Round3IsolatedSaveAndLifecycle.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let store = ConnectionStore(defaults: defaults, keyStore: InMemoryKeyStore())
        let model = AppContainer(
            store: store,
            defaults: defaults,
            discovery: WifiConnectionManager.DiscoveryPaths { WifiConnectionManager.ScanResult(broadcast: [], mdns: []) }
        )
        let pcId = "mid:den"
        store.setPcStreamOverride(StreamSettingsOverride(resolution: .r1440p, soundFormat: .surround71), for: pcId)

        var editedVideo = StreamQuickSettings(resolution: .r4k, maxBitrateKbps: 100_000, soundFormat: .stereo)
        model.saveLiveVideoSettingsForPc(connectionId: pcId, settings: editedVideo)
        XCTAssertEqual(store.pcStreamOverride(for: pcId).resolution, .r4k)
        XCTAssertEqual(store.pcStreamOverride(for: pcId).soundFormat, .surround71, "Video Save preserves Audio override")

        editedVideo.resolution = .r720p
        editedVideo.soundFormat = .surround51
        model.saveLiveAudioSettingsForPc(connectionId: pcId, settings: editedVideo)
        XCTAssertEqual(store.pcStreamOverride(for: pcId).resolution, .r4k, "Audio Save preserves Video override")
        XCTAssertEqual(store.pcStreamOverride(for: pcId).soundFormat, .surround51)

        // B-06 & APP-EDGE-26..28: Production Play window open/close drives lifecycleState without manual mutation.
        model.windowAppeared()
        model.screen.hostBridge.handleScreenEvent(.openPlayWindow)
        XCTAssertTrue(model.lifecycleState.playWindowOpen, "B-06: production open must set playWindowOpen")
        XCTAssertFalse(model.screen.frameMailbox.isRenderPaused, "B-06: opening Play must unpause Metal rendering")
        XCTAssertTrue(model.lifecycleState.shouldHoldDisplayWake)

        // Closing Main window while Play stays open keeps Play rendering & UI ticks LIVE (APP-EDGE-26).
        model.windowDisappeared()
        XCTAssertFalse(model.screen.frameMailbox.isRenderPaused)
        XCTAssertFalse(model.uiAnimationsPaused)

        model.setPlayWindowOcclusion(true)
        XCTAssertTrue(model.screen.frameMailbox.isRenderPaused)
        model.setPlayWindowOcclusion(false)
        XCTAssertFalse(model.screen.frameMailbox.isRenderPaused)

        model.handleDisplaysDidSleep()
        XCTAssertTrue(model.screen.frameMailbox.isRenderPaused)
        model.handleDisplaysDidWake()
        XCTAssertFalse(model.screen.frameMailbox.isRenderPaused)

        model.handlePlayWindowClosed()
        XCTAssertFalse(model.lifecycleState.playWindowOpen)
        XCTAssertTrue(model.screen.frameMailbox.isRenderPaused)
    }

    func testGuestAudioOnlyPatchAndAudioRouteKeepVideoAlive() async throws {
        let env = try await makeLiveEnvironment()
        defer { env.cleanup() }
        let coordinator = makeCoordinator(wifi: env.manager)
        coordinator.start()
        defer { coordinator.stop() }

        let viewer = try XCTUnwrap(coordinator.ensureViewer())
        env.sat.screenStreamCreateJSON = """
        {"ok":true,"streamId":815,"port":\(env.ports.udp),
         "salt":"00112233445566778899aabbccddeeff","viewerTag":"\(viewer.tagHex)",
         "aead":"aes256gcm","fastPath":1,"audioChannels":8,"capturedChannels":8,
         "stream":{"streamId":815,"displaySourceId":"disp-1","displayKind":"physical",
           "inputPolicy":"interactive","video":{"codec":"hevc","width":2560,"height":1440,"fps":120}}}
        """
        env.sat.screenStateJSON = """
        {"epoch":30,"apps":[{"id":"desktop","kind":"desktop","name":"Desktop","running":true}],
         "app":{"id":"desktop","state":"running"},"video":{"on":"other"},"audio":{"on":"other","route":"picture"},
         "multiStream":{"supported":true,"callerRole":"guest","maxStreams":4},"stream":null,"ended":null}
        """
        await coordinator.joinMultiStreamAttach(connectionId: env.id, displayId: "disp-1", appId: nil, hasBoundGamepad: false)
        XCTAssertEqual(coordinator.activeSession?.hasVideo, true)

        // B-09b: Guest audio-only PATCH with stream:null MUST keep video alive while updating audio 8 -> 6!
        env.sat.screenStreamPatchJSON = #"{"ok":true,"fastPath":1,"audioChannels":6,"capturedChannels":6}"#
        await coordinator.applyLiveQuickSettings(connectionId: env.id, settings: StreamQuickSettings(soundFormat: .surround51))
        try await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertEqual(coordinator.activeSession?.hasVideo, true, "B-09b: Guest audio-only PATCH must never retire video")
        XCTAssertEqual(coordinator.playWindow.audioStream.channels, 6)
        XCTAssertEqual(coordinator.playWindow.audioStream.capturedChannels, 6)

        // B-09b: Guest setAudioRouteV8 keeps video alive while toggling audio route pc_only -> with_stream.
        await coordinator.setAudioRouteV8(connectionId: env.id, route: .pcOnly)
        try await Task.sleep(nanoseconds: 30_000_000)
        XCTAssertEqual(coordinator.activeSession?.hasVideo, true)
    }

    func testMergeVideoSpecPreserves444ChromaAndHdr10Metadata() {
        let existing444 = ScreenVideoStreamSpec(
            codec: .hevc,
            chroma: .yuv444,
            width: 2560,
            height: 1440,
            fps: 120,
            hdr: .hdr10,
            bitDepth: 10,
            colorSpace: .bt2020pq,
            displayMode: .virtualDriverEncode
        )
        let merged = ScreenMediaSession.mergeVideoSpec(
            existing: existing444,
            codec: .hevc,
            width: 2560,
            height: 1440,
            fps: 60,
            chroma: nil
        )
        XCTAssertEqual(merged.chroma, .yuv444, "B-09b: live PATCH without color change must preserve 4:4:4 chroma")
        XCTAssertEqual(merged.hdr, .hdr10)
        XCTAssertEqual(merged.bitDepth, 10)
        XCTAssertEqual(merged.colorSpace, .bt2020pq)
        XCTAssertEqual(merged.displayMode, .virtualDriverEncode)
        XCTAssertEqual(merged.fps, 60)
    }
}

private extension ScreenCoordinatorMultiStreamTests {

    func makeCoordinator(wifi: WifiConnectionManager) -> ScreenCoordinator {
        ScreenCoordinator(
            wifi: wifi,
            ticker: ManualTicker(),
            audioPlayerFactory: { channels in
                ScreenAudioPlayer(channels: channels, outputFactory: { _ in nil }, routeMonitor: NoopMultiStreamRouteMonitor())
            }
        )
    }

    struct MultiStreamTestEnv {
        let sat: FakeSatellite
        let ports: FakeSatellite.Ports
        let manager: WifiConnectionManager
        let id: String
        let cleanup: () -> Void
    }

    func makeLiveEnvironment() async throws -> MultiStreamTestEnv {
        let sat = try FakeSatellite()
        let ports = try sat.start()
        try sat.requireHTTPSTransport()
        sat.allowScreen = true

        let suite = "ScreenCoordinatorMultiStream.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let store = ConnectionStore(defaults: defaults, keyStore: InMemoryKeyStore())
        let manager = WifiConnectionManager(store: store)
        let server = DiscoveredServer(
            name: "Den PC",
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
        return MultiStreamTestEnv(sat: sat, ports: ports, manager: manager, id: id) {
            sat.stop()
            defaults.removePersistentDomain(forName: suite)
        }
    }
}

private final class NoopMultiStreamRouteMonitor: ScreenOutputRouteMonitoring {
    func start(onOutputLost _: @escaping @Sendable () -> Void) {}
    func stop() {}
}
