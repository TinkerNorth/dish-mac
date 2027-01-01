// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.
//
// Red-first unit tests for all Phase-0 pure `DishCore` reducers:
// `PlayOverlayStack`, `InputOwnershipReducer`, `AppLifecycleState`,
// `ScreenSessionReducer`, `StreamSettingsDomain`, and Protocol 8 wire DTOs.

import DishCore
import Foundation
import XCTest

final class Round3CoreReducersTests: XCTestCase {

    // MARK: - PlayOverlayStack

    func testPlayOverlayStackLifoPrecedenceAndHoldsNeverFabricateCommandBar() {
        var stack = PlayOverlayStack()
        // Setting a hold or opening a confirmation when hidden must NOT force isCommandBarVisible = true.
        stack = reducePlayOverlay(stack, .setHold(.hover, active: true)).state
        XCTAssertFalse(stack.isCommandBarVisible)
        stack = reducePlayOverlay(stack, .setHold(.hover, active: false)).state

        // Open submenu summons command bar and cancels auto-hide.
        let opened = reducePlayOverlay(stack, .openSubmenu(.videoStream))
        stack = opened.state
        XCTAssertTrue(stack.isCommandBarVisible)
        XCTAssertEqual(stack.topSubmenu, .videoStream)
        XCTAssertEqual(opened.effects, [.cancelAutoHideTimer])
        XCTAssertTrue(stack.isBlockingRemoteInput)

        // Stack confirmation above submenu.
        stack = reducePlayOverlay(stack, .openConfirmation(.closeApp(appId: "hades", appName: "Hades II", viewerCount: 2))).state
        XCTAssertNotNil(stack.topConfirmation)

        // Cancel #1 pops confirmation, keeps submenu.
        let c1 = reducePlayOverlay(stack, .cancelPressed(hasOpenAppKitMenu: false, isFullScreen: true, summonWhenEmpty: true))
        stack = c1.state
        XCTAssertNil(stack.topConfirmation)
        XCTAssertEqual(stack.topSubmenu, .videoStream)

        // Open AppKit menu passes Escape to system menu without closing submenu.
        let menuStep = reducePlayOverlay(stack, .cancelPressed(hasOpenAppKitMenu: true, isFullScreen: true, summonWhenEmpty: true))
        XCTAssertEqual(menuStep.effects, [.passToSystemMenu])
        XCTAssertEqual(menuStep.state.topSubmenu, .videoStream)

        // Cancel #2 pops submenu, keeps command bar, arms auto-hide timer.
        let c2 = reducePlayOverlay(stack, .cancelPressed(hasOpenAppKitMenu: false, isFullScreen: true, summonWhenEmpty: true))
        stack = c2.state
        XCTAssertNil(stack.topSubmenu)
        XCTAssertTrue(stack.isCommandBarVisible)
        XCTAssertEqual(c2.effects, [.armAutoHideTimer])

        // Cancel #3 hides command bar.
        stack = reducePlayOverlay(stack, .cancelPressed(hasOpenAppKitMenu: false, isFullScreen: true, summonWhenEmpty: true)).state
        XCTAssertFalse(stack.isCommandBarVisible)
        XCTAssertFalse(stack.isBlockingRemoteInput)

        // Cancel #4 in fullscreen exits fullscreen; in windowed mode summons command bar.
        let fsExit = reducePlayOverlay(stack, .cancelPressed(hasOpenAppKitMenu: false, isFullScreen: true, summonWhenEmpty: true))
        XCTAssertEqual(fsExit.effects, [.exitFullScreen])
        let winSummon = reducePlayOverlay(stack, .cancelPressed(hasOpenAppKitMenu: false, isFullScreen: false, summonWhenEmpty: true))
        XCTAssertTrue(winSummon.state.isCommandBarVisible)
    }

    // MARK: - InputOwnershipReducer

    func testInputOwnershipPausesDesktopMouseAndRemoteInputOnOverlayOrDisplaySleep() {
        let bridge = resolveInputOwnership(InputOwnershipFacts(isPlaySurfaceActive: false))
        XCTAssertEqual(bridge.padFeedMode, .bridgePassThrough)
        XCTAssertFalse(bridge.desktopVirtualMouseEnabled)

        let desktopLive = resolveInputOwnership(InputOwnershipFacts(
            isPlaySurfaceActive: true,
            isPlayKeyWindow: true,
            sessionMode: .desktop,
            overlayBlockingInput: false,
            hasPhysicalController: true
        ))
        XCTAssertEqual(desktopLive.padFeedMode, .playDesktopVirtualMouse)
        XCTAssertTrue(desktopLive.desktopVirtualMouseEnabled)
        XCTAssertTrue(desktopLive.hardwareKbmForwardingEnabled)

        let overlayOpen = resolveInputOwnership(InputOwnershipFacts(
            isPlaySurfaceActive: true,
            isPlayKeyWindow: true,
            sessionMode: .desktop,
            overlayBlockingInput: true,
            hasPhysicalController: true
        ))
        XCTAssertEqual(overlayOpen.padFeedMode, .suppressedForUi)
        XCTAssertFalse(overlayOpen.desktopVirtualMouseEnabled)
        XCTAssertFalse(overlayOpen.hardwareKbmForwardingEnabled)
        XCTAssertTrue(overlayOpen.shouldFlushNeutralGamepad)

        let displaySleep = resolveInputOwnership(InputOwnershipFacts(
            isPlaySurfaceActive: true,
            isPlayKeyWindow: true,
            displaysAsleep: true,
            sessionMode: .game,
            hasPhysicalController: true
        ))
        XCTAssertEqual(displaySleep.padFeedMode, .playGameWithChords, "D-117: display sleep keeps controller forwarding running")
        XCTAssertFalse(displaySleep.shouldFlushNeutralGamepad, "D-117: display sleep must never zero held inputs")
        XCTAssertFalse(displaySleep.hardwareKbmForwardingEnabled)

        let bridgeDisplaySleep = resolveInputOwnership(InputOwnershipFacts(
            isPlaySurfaceActive: false,
            displaysAsleep: true,
            hasPhysicalController: true
        ))
        XCTAssertEqual(bridgeDisplaySleep.padFeedMode, .bridgePassThrough)
        XCTAssertFalse(bridgeDisplaySleep.shouldFlushNeutralGamepad)
    }

    // MARK: - AppLifecycleState

    func testHostPowerTransitionOnlySuspendsAndZerosInputsOnSystemWillSleep() {
        for systemAsleep in [false, true] {
            for displaysAsleep in [false, true] {
                for fact in HostPowerFact.allCases {
                    let decision = decideHostPowerTransition(
                        currentSystemAsleep: systemAsleep,
                        currentDisplaysAsleep: displaysAsleep,
                        fact: fact
                    )
                    let isRealSuspend = fact == .systemWillSleep
                    XCTAssertEqual(decision.zeroHeldInputs, isRealSuspend, "\(fact)")
                    XCTAssertEqual(decision.endSessionsForSleep, isRealSuspend, "\(fact)")
                    XCTAssertEqual(decision.resumeSessionsAfterWake, fact == .systemDidWake, "\(fact)")
                    switch fact {
                    case .systemWillSleep:
                        XCTAssertTrue(decision.systemAsleep)
                        XCTAssertEqual(decision.displaysAsleep, displaysAsleep)
                    case .systemDidWake:
                        XCTAssertFalse(decision.systemAsleep)
                        XCTAssertFalse(decision.displaysAsleep)
                    case .displaysDidSleep:
                        XCTAssertEqual(decision.systemAsleep, systemAsleep)
                        XCTAssertTrue(decision.displaysAsleep)
                    case .displaysDidWake:
                        XCTAssertEqual(decision.systemAsleep, systemAsleep)
                        XCTAssertFalse(decision.displaysAsleep)
                    case .sessionDidResignActive, .sessionDidBecomeActive:
                        XCTAssertEqual(decision.systemAsleep, systemAsleep)
                        XCTAssertEqual(decision.displaysAsleep, displaysAsleep)
                    }
                }
            }
        }
    }

    func testAppLifecycleDecouplesMainFromPlayAndPausesOnOcclusionOrDisplaySleep() {
        var state = AppLifecycleState(
            mainWindowVisible: false,
            playWindowOpen: true,
            playWindowVisible: true,
            playWindowMiniaturized: false,
            playWindowOccluded: false
        )
        XCTAssertFalse(state.isMainWindowLive)
        XCTAssertTrue(state.isPlayWindowLive)
        XCTAssertTrue(state.isAnyWindowLive, "Closing Main must keep Play live")
        XCTAssertFalse(state.shouldPauseMetalRender)
        XCTAssertTrue(state.shouldHoldDisplayWake)
        XCTAssertFalse(state.shouldAllowForegroundDiscovery)

        state.playWindowOccluded = true
        XCTAssertTrue(state.shouldPauseMetalRender)
        XCTAssertFalse(state.shouldHoldDisplayWake)

        state.playWindowOccluded = false
        state.displaysAsleep = true
        XCTAssertTrue(state.shouldPauseMetalRender)
        XCTAssertFalse(state.shouldHoldDisplayWake)
    }

    // MARK: - ScreenSessionReducer

    func testScreenSessionReducerDirect201AndGuestImmunity() {
        var pc = ScreenPcState(speaksProtocol8: true, screenGranted: true)
        let offer = ScreenStreamOffer(
            id: 77,
            port: 9880,
            salt: String(repeating: "aa", count: 16),
            viewerTag: "1e79070dc43a730d",
            aead: .aes256gcm
        )

        let created = reduceScreenSession(pc, .http201StreamCreated(offer: offer, displayId: "disp-1", audioRoute: .withStream))
        pc = created.state
        XCTAssertEqual(created.effects, [.openMediaLane(offer), .openPlaySurface, .autoBindControllers])
        XCTAssertTrue(pc.isSelfStreaming)
        XCTAssertEqual(pc.playCta, .returnToStream)

        // Guest GET /api/screen returning video == .other and stream == nil must NOT tear down active v8 stream!
        let guestSnap = ScreenStateResponse(epoch: 9, video: .other, stream: nil)
        let refreshed = reduceScreenSession(pc, .serverStateRefreshed(guestSnap))
        XCTAssertTrue(refreshed.effects.isEmpty)
        XCTAssertEqual(refreshed.state.ownership, .v8(streamId: 77, displayId: "disp-1", audioRoute: .withStream))
    }

    func testScreenSessionReducer403Granularity409ConflictLeaveAndAdminStopped() {
        let pc = ScreenPcState(
            speaksProtocol8: true,
            screenGranted: true,
            ownership: .v8(streamId: 77, displayId: "disp-1", audioRoute: .withStream)
        )

        // Role-scoped 403 FORBIDDEN never revokes screenGranted.
        let forbidden = reduceScreenSession(
            pc,
            .httpError(ScreenHttpErrorPayload(operation: .createStream, status: 403, code: ProtocolConstants.forbiddenCode))
        )
        XCTAssertTrue(forbidden.state.screenGranted)
        XCTAssertTrue(forbidden.effects.isEmpty)

        // 409 VIRTUAL_DISPLAY_LIMIT_REACHED surfaces explicit conflict without silently auto-attaching.
        let conflict = reduceScreenSession(
            pc,
            .httpError(ScreenHttpErrorPayload(
                operation: .createStream,
                status: 409,
                code: ProtocolConstants.virtualDisplayLimitReachedCode,
                error: "Limit reached",
                fallbackAttachDisplayId: "disp-1"
            ))
        )
        XCTAssertEqual(conflict.state.joinConflict?.fallbackAttachDisplayId, "disp-1")
        XCTAssertEqual(conflict.effects.count, 1)

        // Leave sends DELETE ?stopApp=false; sound-alone Leave sends PATCH display:none audio:device_only.
        let keepSound = reduceScreenSession(pc, .leaveRequested(keepSoundAlone: true))
        XCTAssertEqual(keepSound.effects, [.patchV8StreamToSoundAlone(streamId: 77), .closePlaySurface])
        let leaveAll = reduceScreenSession(pc, .leaveRequested(keepSoundAlone: false))
        XCTAssertEqual(leaveAll.effects, [.teardownMediaLane, .closePlaySurface, .deleteV8Stream(streamId: 77, stopApp: false)])

        let adminEnded = reduceScreenSession(pc, .mediaStreamEnded(streamId: 77, reason: .adminStopped))
        XCTAssertEqual(adminEnded.effects, [.teardownMediaLane, .closePlaySurface, .surfaceAdminStopped])

        let revoked = reduceScreenSession(
            pc,
            .httpError(ScreenHttpErrorPayload(operation: .fetchState, status: 403, code: ProtocolConstants.screenNotGrantedCode))
        )
        XCTAssertFalse(revoked.state.screenGranted)
        XCTAssertEqual(revoked.effects, [.revokeScreenGrant, .teardownMediaLane, .closePlaySurface])
    }

    // MARK: - StreamSettingsDomain & Protocol 8 DTOs

    func testVideoAndAudioSettingsOverridesStayStrictlyIsolated() {
        let initial = StreamSettingsOverride(resolution: .r1440p, codec: .av1, soundFormat: .surround71, soundStrategy: .virtualSink)
        let videoPatch = StreamSettingsOverride(resolution: .r4k, maxBitrateKbps: 100_000, soundFormat: .stereo)
        let onlyVideoUpdated = initial.replacingVideo(from: videoPatch)
        XCTAssertEqual(onlyVideoUpdated.resolution, .r4k)
        XCTAssertEqual(onlyVideoUpdated.maxBitrateKbps, 100_000)
        XCTAssertEqual(onlyVideoUpdated.soundFormat, .surround71, "Video Save must preserve Audio override")
        XCTAssertEqual(onlyVideoUpdated.soundStrategy, .virtualSink)

        let audioPatch = StreamSettingsOverride(resolution: .r720p, soundFormat: .surround51, soundStrategy: .loopbackShared)
        let onlyAudioUpdated = initial.replacingAudio(from: audioPatch)
        XCTAssertEqual(onlyAudioUpdated.resolution, .r1440p, "Audio Save must preserve Video override")
        XCTAssertEqual(onlyAudioUpdated.codec, .av1)
        XCTAssertEqual(onlyAudioUpdated.soundFormat, .surround51)
        XCTAssertEqual(onlyAudioUpdated.soundStrategy, .loopbackShared)

        XCTAssertEqual(initial.clearingVideo().soundFormat, .surround71)
        XCTAssertNil(initial.clearingVideo().resolution)
        XCTAssertEqual(initial.clearingAudio().resolution, .r1440p)
        XCTAssertNil(initial.clearingAudio().soundFormat)
    }

    func testProtocol8CompactReplyDecodesFastPathIntAndSynthesizesDirectOffer() throws {
        let json = """
        {
          "ok": true,
          "fastPath": 2,
          "streamId": 912,
          "port": 9884,
          "salt": "00112233445566778899aabbccddeeff",
          "viewerTag": "1e79070dc43a730d",
          "aead": "aes256gcm",
          "audioChannels": 8,
          "capturedChannels": 6,
          "stream": {
            "streamId": 912,
            "displaySourceId": "vdd-1",
            "displayKind": "virtual",
            "ownerRole": "admin",
            "inputPolicy": "interactive",
            "video": {"codec": "hevc", "width": 2560, "height": 1440, "fps": 120}
          }
        }
        """
        let reply = try JSONDecoder().decode(MultiStreamCompactReplyDto.self, from: Data(json.utf8))
        XCTAssertTrue(reply.ok)
        XCTAssertEqual(reply.fastPath, 2)
        let offer = try XCTUnwrap(reply.makeStreamOffer())
        XCTAssertEqual(offer.id, 912)
        XCTAssertEqual(offer.port, 9884)
        XCTAssertEqual(offer.video?.width, 2560)
        XCTAssertEqual(offer.video?.fps, 120)
        XCTAssertEqual(offer.audio?.channels, 8)
        XCTAssertEqual(offer.audio?.capturedChannels, 6)
        XCTAssertEqual(MultiStreamCallerRole(wireName: "admin"), .admin)
        XCTAssertEqual(MultiStreamCallerRole(wireName: "viewer"), .guest)
        XCTAssertEqual(CreateStreamDisplaySource.createVirtual(width: 1920, height: 1080, refreshHz: 60).mode, "create_virtual")
        XCTAssertEqual(MultiStreamAudioRoute.withStream.rawValue, "with_stream")
        XCTAssertEqual(MultiStreamAudioRoute.pcOnly.rawValue, "pc_only")
    }
}
