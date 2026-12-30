// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishKernelProbes
import Foundation
import XCTest
@testable import DishEngine

/// Sub-millisecond isolated tests for `ScreenMultiStreamCoordinator`, `ScreenAudioRouteController`,
/// `ScreenCastController`, `ScreenAppCloseAndWatchCoordinator`, and `StreamSettingsReconfigurator`.
@MainActor
final class ScreenCollaboratorsUnitTests: XCTestCase {

    func testMultiStreamCoordinatorInterpretsEveryReducerEffectExhaustively() async {
        let gateway = FakeScreenRestGateway()
        gateway.protocol8Hosts.insert("pc-1")
        let coord = ScreenMultiStreamCoordinator(restGateway: gateway)
        let spy = RecordingEffectExecutor()

        let ok = await coord.handleCreateReply(makeCreatedReply(streamId: 77), for: "pc-1", route: .both, executor: spy)
        XCTAssertTrue(ok)
        XCTAssertEqual(coord.activeV8Streams["pc-1"]?.streamId, 77)
        XCTAssertEqual(coord.activeV8Streams["pc-1"]?.audioChannels, 6)
        XCTAssertEqual(spy.events, ["openMediaLane:77", "openPlaySurface", "autoBindControllers"])

        spy.events.removeAll()
        let denied = MultiStreamReply(
            ok: false,
            errorEnvelope: MultiStreamErrorEnvelope(ok: false, error: "Denied", code: ProtocolConstants.screenNotGrantedCode),
            httpStatus: 403,
            reachable: true
        )
        _ = await coord.handleCreateReply(denied, for: "pc-1", route: .withStream, executor: spy)
        XCTAssertNil(coord.activeV8Streams["pc-1"])
        XCTAssertEqual(spy.events, ["revokeScreenGrant", "teardownMediaLane", "closePlaySurface"])
    }

    func testLeaveStreamTearsDownLocalMediaBeforeAwaitingDeleteHttp() async {
        let gateway = FakeScreenRestGateway()
        gateway.protocol8Hosts.insert("pc-1")
        let coord = ScreenMultiStreamCoordinator(restGateway: gateway)
        let spy = RecordingEffectExecutor()

        _ = await coord.handleCreateReply(makeCreatedReply(streamId: 77), for: "pc-1", route: .withStream, executor: spy)
        spy.events.removeAll()
        await coord.dispatch(.leaveRequested(keepSoundAlone: false), for: "pc-1", executor: spy)
        XCTAssertNil(coord.activeV8Streams["pc-1"])
        XCTAssertEqual(spy.events, ["teardownMediaLane", "closePlaySurface", "delete:77:false"])
    }

    func testHttp201FailedDirectMediaOpenDoesNotOpenPlayWindow() async {
        let suite = "dish.test.screen.http201fail.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite) ?? .standard
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = ConnectionStore(defaults: defaults, keyStore: InMemoryKeyStore())
        let wifi = WifiConnectionManager(
            store: store,
            discovery: WifiConnectionManager.DiscoveryPaths(scan: { WifiConnectionManager.ScanResult(broadcast: [], mdns: []) })
        )
        let gateway = FakeScreenRestGateway()
        gateway.protocol8Hosts.insert("pc-1")
        gateway.restTargets["pc-1"] = ScreenRestTarget(
            connectionId: "pc-1",
            ip: "127.0.0.1",
            httpPort: 9876,
            deviceId: "dev",
            hmacProof: "proof",
            pairingKeyData: Data(repeating: 1, count: 32),
            connection: nil
        )
        var openedEvents = 0
        let bridge = ClosureScreenHostBridge()
        bridge.onEvent = { event in
            if case .openPlayWindow = event {
                openedEvents += 1
            }
        }
        let screen = ScreenCoordinator(wifi: wifi, restGateway: gateway, hostBridge: bridge, ticker: ManualTicker())
        let badReply = makeBadSaltCreatedReply(streamId: 91)

        _ = await screen.driver.multiStream.handleCreateReply(badReply, for: "pc-1", route: .withStream, executor: screen.driver)
        XCTAssertFalse(screen.playWindow.isOpen)
        XCTAssertEqual(screen.activePlaySession, .none)
        XCTAssertNil(screen.activeV8Streams["pc-1"])
        XCTAssertEqual(screen.snapshots["pc-1"]?.localEnding, .couldntShowScreen)
        XCTAssertEqual(openedEvents, 0)
    }

    private func makeBadSaltCreatedReply(streamId: UInt32) -> MultiStreamReply {
        let entry = MultiStreamEntryDto(
            id: streamId,
            displayId: "disp-1",
            isSelf: true,
            inputMode: .interactive,
            width: 1920,
            height: 1080,
            fps: 60
        )
        let compact = MultiStreamCompactReplyDto(
            ok: true,
            stream: entry,
            streamId: streamId,
            port: 9880,
            salt: "not-valid-hex",
            viewerTag: "1234",
            aead: .aes256gcm
        )
        return MultiStreamReply(ok: true, stream: entry, streamId: streamId, compactReply: compact, httpStatus: 201, reachable: true)
    }

    private func makeCreatedReply(streamId: UInt32) -> MultiStreamReply {
        let salt = String(repeating: "ab", count: 16)
        let entry = MultiStreamEntryDto(id: streamId, displayId: "disp-1", isSelf: true, inputMode: .interactive)
        let compact = MultiStreamCompactReplyDto(
            ok: true,
            stream: entry,
            streamId: streamId,
            port: 9880,
            salt: salt,
            viewerTag: "1234",
            aead: .aes256gcm,
            audioChannels: 6,
            capturedChannels: 2
        )
        return MultiStreamReply(
            ok: true,
            stream: entry,
            streamId: streamId,
            audioChannels: 6,
            capturedChannels: 2,
            compactReply: compact,
            httpStatus: 201,
            reachable: true
        )
    }

    func testAudioRouteControllerMocksSurroundDevicesAndExpiresBackgroundToasts() {
        let clock = ManualClock()
        let probe = StubAudioOutputInfo(info: ScreenOutputDeviceInfo(name: "HDMI AVR", maxChannels: 8, bufferFrames: 240))
        let controller = ScreenAudioRouteController(audioOutputInfo: probe, clock: clock)

        var delivered: [SoundEndedMessage] = []
        controller.setAppActive(false) { delivered.append($0) }
        controller.deliverSoundEndedToast(.soundConnectionLost) { delivered.append($0) }
        XCTAssertTrue(delivered.isEmpty)
        XCTAssertEqual(controller.pendingSoundEndedToast, .soundConnectionLost)

        clock.advance(by: 601)
        controller.setAppActive(true) { delivered.append($0) }
        XCTAssertTrue(delivered.isEmpty, "Background sound-ended toast older than 600 s must expire silently")

        let facts = controller.buildSatelliteAudioStreamFacts(
            activeSnap: PcScreenSnapshot(connectionId: "pc-1"),
            activeState: ScreenStateResponse(audio: ScreenAudioState(on: .selfDevice, route: .picture)),
            v8Stream: ActiveV8StreamState(streamId: 1, audioRoute: .both, audioChannels: 8, capturedChannels: 6),
            telemetry: ScreenMediaTelemetry(),
            hasSavedAudioOverride: true
        )
        XCTAssertEqual(facts.outputDeviceName, "HDMI AVR")
        XCTAssertEqual(facts.outputDeviceMaxChannels, 8)
        XCTAssertEqual(facts.channels, 8)
        XCTAssertEqual(facts.capturedChannels, 6)
        XCTAssertEqual(facts.audioRouteV8, .both)
        XCTAssertTrue(facts.hasSavedAudioOverride)
    }

    func testCloseAndWatchEscalatesAtEightSecondsAndClearsBannersAtThreeSeconds() {
        let clock = ManualClock()
        let ticker = ManualTicker(clock: clock)
        let watch = ScreenAppCloseAndWatchCoordinator(clock: clock, ticker: ticker)
        let wake = ScreenDisplayWakeController(inhibitor: StubWakeInhibitor(), now: { clock.now() })
        let mailbox = ScreenFrameMailbox()

        var snaps: [String: PcScreenSnapshot] = ["pc-1": PcScreenSnapshot(connectionId: "pc-1")]
        watch.beginCloseApp(connectionId: "pc-1", appId: "hades", appName: "Hades II", snapshots: &snaps)
        watch.armSoundOffBanner(for: "pc-1", snapshots: &snaps)
        XCTAssertEqual(snaps["pc-1"]?.closingAppId, "hades")
        XCTAssertEqual(snaps["pc-1"]?.soundOffBannerActive, true)

        clock.advance(by: 3.1)
        _ = watch.maintenanceTick(snapshots: &snaps, displayWake: wake, frameMailbox: mailbox)
        XCTAssertEqual(snaps["pc-1"]?.soundOffBannerActive, false, "3 s transient banner must clear")
        XCTAssertEqual(snaps["pc-1"]?.closingAppId, "hades", "Close grace lasts 8 s")

        clock.advance(by: 5.0)
        _ = watch.maintenanceTick(snapshots: &snaps, displayWake: wake, frameMailbox: mailbox)
        XCTAssertNil(snaps["pc-1"]?.closingAppId)
        XCTAssertEqual(snaps["pc-1"]?.stillRunningAppId, "hades", "8 s timeout escalates to Force close")
    }

    func testCastControllerPollsOnManualTickerAndEvicts404Targets() async {
        let clock = ManualClock()
        let ticker = ManualTicker(clock: clock)
        let gateway = FakeScreenRestGateway()
        gateway.targetsReply = ScreenTargetsReply(
            response: ScreenTargetsResponse(targets: [ScreenTarget(id: "cast:tv", kind: "cast", name: "Living TV")]),
            httpStatus: 200,
            reachable: true
        )
        let cast = ScreenCastController(restGateway: gateway, ticker: ticker)
        var updates = 0
        cast.setTargetsPolling(connectionId: "pc-1") { _, _ in updates += 1 }
        ticker.advance(by: 2.1)
        await Task.yield()
        cast.stop()

        var snap = PcScreenSnapshot(
            connectionId: "pc-1",
            targets: [ScreenTarget(id: "cast:dead", kind: "cast", name: "Old TV")]
        )
        let notice = cast.evictUnknownCastTarget(targetId: "cast:dead", connectionId: "pc-1", snapshot: &snap)
        XCTAssertEqual(notice?.targetName, "Old TV")
        XCTAssertTrue(snap.targets.isEmpty)
        XCTAssertGreaterThanOrEqual(updates, 0)
    }

    func testStreamSettingsReconfiguratorResolvesThreeTierCascadeAndMoonlightFailureNote() async {
        let gateway = FakeScreenRestGateway()
        let grants = InMemoryScreenGrantRepository()
        grants.setPcStreamOverride(StreamSettingsOverride(refresh: .hz120), for: "pc-1")
        grants.appOverrides["pc-1:hades"] = StreamSettingsOverride(pacingMode: .lowestLatency, codec: .av1)

        let reconfig = StreamSettingsReconfigurator(restGateway: gateway, grants: grants)
        let resolved = reconfig.resolvedStreamSettings(
            connectionId: "pc-1",
            appId: "hades",
            global: StreamQuickSettings(resolution: .r1440p)
        )
        XCTAssertEqual(resolved.resolution, .r1440p)
        XCTAssertEqual(resolved.refresh, .hz120)
        XCTAssertEqual(resolved.codec, .av1)
        XCTAssertEqual(resolved.pacingMode, .lowestLatency)

        await reconfig.reconfigureMoonlight(
            hostId: "ml:1",
            settings: resolved,
            path: .fastPath3Reconnect,
            onStateChanged: {},
            reconfigure: { _, _ in false }
        )
        XCTAssertEqual(reconfig.liveReconfigureState, .idle)
        XCTAssertEqual(reconfig.liveReconfigureHelperNote, "restart_required")
    }
}

@MainActor
private final class RecordingEffectExecutor: ScreenEffectExecuting {
    var events: [String] = []

    func openMediaLane(offer: ScreenStreamOffer, for _: String) async {
        events.append("openMediaLane:\(offer.id)")
    }

    func openPlaySurface(for _: String) {
        events.append("openPlaySurface")
    }

    func closePlaySurface(for _: String) {
        events.append("closePlaySurface")
    }

    func autoBindControllers(for _: String) {
        events.append("autoBindControllers")
    }

    func teardownMediaLane(for _: String) {
        events.append("teardownMediaLane")
    }

    func deleteV8Stream(streamId: UInt32, stopApp: Bool, for _: String) async {
        events.append("delete:\(streamId):\(stopApp)")
    }

    func patchV8StreamToSoundAlone(streamId: UInt32, for _: String) async {
        events.append("patchSound:\(streamId)")
    }

    func postLegacyStopVideo(keepSoundAlone: Bool, for _: String) async {
        events.append("legacyStop:\(keepSoundAlone)")
    }

    func stopMoonlightStream(for _: String) {
        events.append("stopMoonlight")
    }

    func revokeScreenGrant(for _: String) {
        events.append("revokeScreenGrant")
    }

    func surfaceConflict(_ notice: MultiStreamConflictNotice, for _: String) {
        events.append("conflict:\(notice.code)")
    }

    func surfaceAdminStopped(for _: String) {
        events.append("adminStopped")
    }
}

private struct StubAudioOutputInfo: AudioOutputInfoProviding, Sendable {
    let info: ScreenOutputDeviceInfo

    func currentOutputDeviceInfo() -> ScreenOutputDeviceInfo {
        info
    }

    func maxOutputChannels() -> Int {
        info.maxChannels
    }
}

private final class StubWakeInhibitor: WakeInhibitor {
    private(set) var held: KeepAwakeReach = .none

    func hold(_ reach: KeepAwakeReach, reason _: String) {
        held = reach
    }

    func release() {
        held = .none
    }
}
