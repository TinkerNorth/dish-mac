// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishEngine
import DishKernelProbes
import MediaPlayer
import XCTest
@testable import Dish

final class PlayWindowMappersTests: XCTestCase {

    func testPlayWindowTitleBannerAndCommandControls() {
        let facts = PlayWindowFacts(
            isOpen: true,
            connectionId: "mid:den",
            pcName: "Den",
            appId: "steam-bp",
            appName: "Steam Big Picture",
            isDesktop: false,
            hasFirstPicture: true,
            audioRoute: .off,
            audioOn: .none,
            hostSoundSupported: true,
            soundOffBannerActive: true
        )
        let windowed = playWindowState(facts: facts, isFullScreen: false)
        XCTAssertEqual(windowed.windowTitle, "Steam Big Picture · Den")
        XCTAssertEqual(windowed.overlayTitle, "Steam Big Picture · Den")
        XCTAssertEqual(windowed.banner?.text, "Sound off")
        XCTAssertEqual(windowed.resumeTitle, "Resume")
        XCTAssertEqual(windowed.leaveStreamTitle, "Leave stream")
        XCTAssertEqual(windowed.telemetryTitle, "Telemetry")
        XCTAssertEqual(windowed.soundAction.title, "Audio stream")
        XCTAssertEqual(windowed.soundAction.intent, .audioStream)
        XCTAssertTrue(windowed.soundAction.isEnabled)
        XCTAssertEqual(windowed.audioStream.routeChoice, .off)
        XCTAssertEqual(windowed.fullScreenTitle, "Full screen")
        XCTAssertEqual(windowed.closeAppTitle, "Close app")
        XCTAssertEqual(windowed.closeConfirm?.confirm, "Close app")
        XCTAssertTrue(windowed.canCloseApp)
        XCTAssertFalse(windowed.canForceClose)

        let fullScreen = playWindowState(facts: facts, isFullScreen: true)
        XCTAssertEqual(fullScreen.fullScreenTitle, "Exit full screen")
    }

    func testCleanLiveDesktopStreamHasZeroRestChromeAndCannotCloseDesktop() {
        let facts = PlayWindowFacts(
            isOpen: true,
            connectionId: "mid:den",
            pcName: "Den",
            appId: "desktop",
            appName: "Desktop",
            isDesktop: true,
            hasFirstPicture: true,
            audioRoute: .picture,
            audioOn: .selfDevice,
            hostSoundSupported: true
        )
        let state = playWindowState(facts: facts, isFullScreen: false)
        XCTAssertEqual(state.windowTitle, "Desktop · Den")
        XCTAssertNil(state.banner, "D-96: zero persistent banner/chrome at rest over clean live video")
        XCTAssertEqual(state.soundAction.title, "Audio stream")
        XCTAssertEqual(state.soundAction.intent, .audioStream)
        XCTAssertTrue(state.soundAction.isEnabled)
        XCTAssertEqual(state.audioStream.routeChoice, .withScreen)
        XCTAssertFalse(state.canCloseApp)
        XCTAssertNil(state.closeConfirm)
        XCTAssertFalse(state.canForceClose)
    }

    func testPlayOverlaySoundControlHandlesUnsupportedAndOtherDeviceStates() {
        let unsupported = PlayWindowFacts(
            isOpen: true,
            connectionId: "mid:den",
            pcName: "Den",
            appId: "desktop",
            appName: "Desktop",
            isDesktop: true,
            hasFirstPicture: true,
            audioRoute: .picture,
            audioOn: .none,
            hostSoundSupported: false
        )
        let unsupportedState = playWindowState(facts: unsupported, isFullScreen: false)
        XCTAssertEqual(unsupportedState.soundAction.title, "Audio stream")
        XCTAssertEqual(unsupportedState.soundAction.intent, .audioStream)
        XCTAssertTrue(unsupportedState.soundAction.isEnabled)
        XCTAssertFalse(unsupportedState.audioStream.hostSupportsSound)

        let moonlightMuted = PlayWindowFacts(
            isOpen: true,
            connectionId: "moonlight:den",
            pcName: "Den",
            appId: "desktop",
            appName: "Desktop",
            isDesktop: true,
            hasFirstPicture: true,
            audioRoute: .picture,
            audioOn: .selfDevice,
            hostSoundSupported: true,
            isMoonlight: true
        )
        let moonlightState = playWindowState(facts: moonlightMuted, isFullScreen: false)
        XCTAssertEqual(moonlightState.soundAction.title, "Audio stream")
        XCTAssertEqual(moonlightState.soundAction.intent, .audioStream)
        XCTAssertTrue(moonlightState.soundAction.isEnabled)
        XCTAssertTrue(moonlightState.audioStream.isMoonlight)
    }

    func testPlayMenuRoutesToFocusedCardWhenPlayWindowIsNotKeyAndExposesD96Items() {
        let playWindowFacts = PlayWindowFacts(
            isOpen: true,
            connectionId: "mid:a",
            pcName: "PC A",
            appId: "steam-bp",
            appName: "Steam Big Picture",
            isDesktop: false,
            hasFirstPicture: true,
            stillRunningAppId: "steam-bp",
            stillRunningAppName: "Steam Big Picture",
            audioRoute: .off,
            audioOn: .none,
            hostSoundSupported: true
        )
        let cardSpec = PlayCardCommandSpec(canShowHere: true, canSoundHere: true, canSoundWithScreen: false, canStop: true)
        let focusedCard = FocusedCardTarget(
            id: "mid:b",
            kind: .play,
            groups: playCardCommandGroups(cardSpec),
            canOpen: true
        ) { _ in }

        let mainActive = playMenuState(facts: playWindowFacts, isPlayWindowActive: false, focusedCard: focusedCard)
        XCTAssertTrue(mainActive.canShowHere)
        XCTAssertTrue(mainActive.canSoundHere)
        XCTAssertFalse(mainActive.soundHereTargetsPlayWindow)
        XCTAssertTrue(mainActive.canToggleTelemetry)
        XCTAssertTrue(mainActive.canLeaveStream)
        XCTAssertTrue(mainActive.canStop)
        XCTAssertFalse(mainActive.stopTargetsPlayWindow)
        XCTAssertTrue(mainActive.canToggleFullScreen)
        XCTAssertFalse(mainActive.canCloseApp)
        XCTAssertFalse(mainActive.canForceClose)

        let playActive = playMenuState(facts: playWindowFacts, isPlayWindowActive: true, focusedCard: focusedCard)
        XCTAssertFalse(playActive.canShowHere)
        XCTAssertFalse(playActive.canSoundHere)
        XCTAssertTrue(playActive.canSoundWithScreen)
        XCTAssertTrue(playActive.soundWithScreenTargetsPlayWindow)
        XCTAssertTrue(playActive.canToggleMute)
        XCTAssertTrue(playActive.isMuted)
        XCTAssertTrue(playActive.canToggleTelemetry)
        XCTAssertTrue(playActive.canLeaveStream)
        XCTAssertTrue(playActive.canCloseApp)
        XCTAssertTrue(playActive.canForceClose)
        XCTAssertTrue(playActive.canStop)
        XCTAssertTrue(playActive.stopTargetsPlayWindow)
    }

    @MainActor
    func testPlayWindowControllerDefaultsToZeroChromePausesOnMenuAndArtworkRenders() {
        let controller = PlayWindowController(ticker: ManualTicker())
        XCTAssertFalse(controller.overlayVisible, "D-96: overlay must start hidden at rest")
        controller.handleMouseMoved()
        XCTAssertFalse(controller.overlayVisible, "D-96: passive mouseMoved must never summon overlay")
        controller.summonOverlay()
        XCTAssertTrue(controller.overlayVisible)
        controller.setMenuOpen(true)
        XCTAssertTrue(controller.shouldPauseAutoHide)
        controller.setMenuOpen(false)
        controller.dismissOverlay()
        XCTAssertFalse(controller.overlayVisible)

        let artwork = dishNowPlayingArtwork()
        let img = artwork.image(at: CGSize(width: 128, height: 128))
        XCTAssertEqual(img?.size, CGSize(width: 128, height: 128))
        let info = SystemScreenNowPlayingGateway.infoDictionary(title: "PC sound", playing: true, artwork: artwork)
        XCTAssertNotNil(info[MPMediaItemPropertyArtwork])
        XCTAssertEqual(info[MPMediaItemPropertyTitle] as? String, "PC sound")
        XCTAssertEqual(info[MPMediaItemPropertyArtist] as? String, "Dish")
    }

    @MainActor
    func testPlayWindowControllerCoalescesMouseMovedIntoSingleTimer() {
        let controller = PlayWindowController(ticker: ManualTicker())
        defer { controller.cancelAutoHide() }
        // D-96: passive mouse movement at rest never summons the overlay or arms a timer.
        controller.handleMouseMoved()
        XCTAssertFalse(controller.overlayVisible)
        XCTAssertNil(controller.activeHideTimerIdentity)

        // Once the overlay is summoned, repeated mouse movement coalesces into a single Timer.
        controller.summonOverlay()
        let firstTimer = controller.activeHideTimerIdentity
        XCTAssertNotNil(firstTimer)
        for _ in 0 ..< 100 {
            controller.handleMouseMoved()
        }
        XCTAssertEqual(controller.activeHideTimerIdentity, firstTimer)
        XCTAssertTrue(controller.overlayVisible)
    }

    func testPlayWindowDefaultSizeClampsTo85PercentPreserving16By9AndFloor() {
        XCTAssertEqual(
            playWindowDefaultSize(availableFrame: CGRect(x: 0, y: 0, width: 2560, height: 1440)),
            CGSize(width: 1280, height: 720)
        )
        XCTAssertEqual(
            playWindowDefaultSize(availableFrame: CGRect(x: 0, y: 0, width: 1280, height: 800)),
            CGSize(width: 1088, height: 612)
        )
        XCTAssertEqual(
            playWindowDefaultSize(availableFrame: CGRect(x: 0, y: 0, width: 400, height: 300)),
            CGSize(width: 480, height: 270)
        )
    }

    func testMenuBarAndDockMenusShowSoundAloneWithTitleCaseStop() {
        let soundAlone = MenuBarSoundFacts(connectionId: "mid:den", pcName: "Den", isHoldingSoundAlone: true)
        let menuBar = menuBarState(connections: [], slots: [], soundAlone: soundAlone)
        XCTAssertEqual(menuBar.soundAloneStatus, "Sound on Den")
        XCTAssertEqual(menuBar.stopSoundTitle, "Stop Playing the Sound")
        XCTAssertEqual(menuBar.soundAloneConnectionId, "mid:den")

        let dock = dockMenuState(connections: [], slots: [], soundAlone: soundAlone)
        XCTAssertEqual(dock.soundAloneStatus, "Sound on Den")
        XCTAssertEqual(dock.stopSoundTitle, "Stop Playing the Sound")
        XCTAssertEqual(dock.soundAloneConnectionId, "mid:den")

        let idle = menuBarState(connections: [], slots: [], soundAlone: MenuBarSoundFacts())
        XCTAssertNil(idle.soundAloneStatus)
        XCTAssertNil(idle.stopSoundTitle)
    }

    func testSoundEndedAndAutoBindToastTitles() {
        XCTAssertEqual(soundEndedToastTitle(.anotherDeviceTookSound), "Another device took the sound")
        XCTAssertEqual(soundEndedToastTitle(.couldntPlaySound), "Couldn't play the sound")
        XCTAssertEqual(soundEndedToastTitle(.soundConnectionLost), "Sound connection lost")
        XCTAssertEqual(soundEndedToastTitle(.soundStopped), "Sound stopped")

        let single = PlayAutoBindNotice(
            connectionId: "mid:den",
            pcName: "Den",
            controllerNames: ["DualSense"],
            slotIds: ["gc:1"]
        )
        XCTAssertEqual(autoBindToastTitle(single), "DualSense bound to Den")

        let plural = PlayAutoBindNotice(
            connectionId: "mid:den",
            pcName: "Den",
            controllerNames: ["DualSense", "Xbox Wireless"],
            slotIds: ["gc:1", "gc:2"]
        )
        XCTAssertEqual(autoBindToastTitle(plural), "2 controllers bound to Den")
    }

    func testLiveReconfigurePillsAndThisSessionPromotionActions() {
        var facts = PlayWindowFacts(
            isOpen: true,
            connectionId: "mid:den",
            pcName: "Den",
            appId: "hades",
            appName: "Hades II",
            isDesktop: false,
            hasFirstPicture: true,
            liveReconfigureState: .applying,
            liveReconfigureHelperNote: "restart_required",
            hostCapabilities: StreamHostCapabilityGate(supportsAv1: false, supportsPyroWave: false, supportsChroma444: false),
            displayMetrics: ScreenDisplayMetrics(width: 3456, height: 2234, refreshHz: 120, supportsHdr10: true)
        )
        let applyingState = playWindowState(facts: facts, isFullScreen: false)
        XCTAssertEqual(applyingState.banner?.text, "Applying…")
        XCTAssertEqual(applyingState.banner?.mark, .spinner)
        XCTAssertEqual(applyingState.quickSettings.scopeLabel, "This session")
        XCTAssertEqual(applyingState.quickSettings.saveForGameLabel, "Save video for this game")
        XCTAssertEqual(applyingState.quickSettings.saveForPcLabel, "Save video for this PC")
        XCTAssertEqual(applyingState.quickSettings.resetLabel, "Reset video to default")
        XCTAssertEqual(applyingState.quickSettings.liveHelperNote, "Restart stream to apply.")
        XCTAssertEqual(applyingState.quickSettings.unsupportedNote, "Not supported on this PC")
        XCTAssertFalse(applyingState.quickSettings.codecOptions.contains { $0.value == .av1 })

        facts.liveReconfigureState = .switching
        facts.isDesktop = true
        let switchingState = playWindowState(facts: facts, isFullScreen: false)
        XCTAssertEqual(switchingState.banner?.text, "Switching…")
        XCTAssertNil(switchingState.quickSettings.saveForGameLabel, "Desktop sessions offer Save video for this PC only")
        XCTAssertEqual(switchingState.quickSettings.saveForPcLabel, "Save video for this PC")
    }
}
