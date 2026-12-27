// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishEngine
import MediaPlayer
import XCTest
@testable import Dish

final class PlayWindowMappersTests: XCTestCase {

    func testPlayWindowTitleAndTitleCaseMenuItems() {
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
            telemetry: ScreenMediaTelemetry(width: 1920, height: 1080, fps: 60, latencyMs: 12)
        )
        let windowed = playWindowState(facts: facts, isFullScreen: false)
        XCTAssertEqual(windowed.windowTitle, "Steam Big Picture · Den")
        XCTAssertEqual(windowed.pillTitle, "Den")
        XCTAssertEqual(windowed.pillStatus?.text, "Sound off")
        XCTAssertTrue(windowed.keepPillVisible)
        XCTAssertEqual(windowed.soundItem?.title, "Sound with the Screen")
        XCTAssertEqual(windowed.soundItem?.isEnabled, true)
        XCTAssertEqual(windowed.fullScreenTitle, "Full Screen")
        XCTAssertEqual(windowed.closeAppTitle, "Close App")
        XCTAssertEqual(windowed.closeConfirm?.confirm, "Close app")
        XCTAssertTrue(windowed.canCloseApp)
        XCTAssertEqual(windowed.pictureFigures, "1920 × 1080 · 60 fps · 12 ms")

        let fullScreen = playWindowState(facts: facts, isFullScreen: true)
        XCTAssertEqual(fullScreen.fullScreenTitle, "Exit Full Screen")
    }

    func testDesktopPlayWindowUsesDesktopPrefixAndCannotCloseDesktop() {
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
        XCTAssertEqual(state.pillTitle, "Den")
        XCTAssertNil(state.pillStatus)
        XCTAssertFalse(state.keepPillVisible)
        XCTAssertNil(state.soundItem)
        XCTAssertFalse(state.canCloseApp)
        XCTAssertNil(state.closeConfirm)
    }

    func testPlayPillShowsDisabledSoundHereWhenUnsupportedAndSoundHereWhenOtherHoldsSound() {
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
        XCTAssertEqual(unsupportedState.soundItem?.title, "Sound Here")
        XCTAssertEqual(unsupportedState.soundItem?.isEnabled, false)
        XCTAssertEqual(unsupportedState.soundItem?.accessibilityHint, "Sound not supported")

        let otherSound = PlayWindowFacts(
            isOpen: true,
            connectionId: "mid:den",
            pcName: "Den",
            appId: "desktop",
            appName: "Desktop",
            isDesktop: true,
            hasFirstPicture: true,
            audioRoute: .device,
            audioOn: .other,
            hostSoundSupported: true
        )
        let otherState = playWindowState(facts: otherSound, isFullScreen: false)
        XCTAssertEqual(otherState.soundItem?.title, "Sound Here")
        XCTAssertEqual(otherState.soundItem?.isEnabled, true)
    }

    func testPlayMenuRoutesToFocusedCardWhenPlayWindowIsNotKeyAndHandlesSoundOff() {
        let playWindowFacts = PlayWindowFacts(
            isOpen: true,
            connectionId: "mid:a",
            pcName: "PC A",
            appId: "steam-bp",
            appName: "Steam Big Picture",
            isDesktop: false,
            hasFirstPicture: true,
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

        // Main window key with PC B's card focused while PC A's Play window sits open behind it.
        let mainActive = playMenuState(facts: playWindowFacts, isPlayWindowActive: false, focusedCard: focusedCard)
        XCTAssertTrue(mainActive.canShowHere)
        XCTAssertTrue(mainActive.canSoundHere)
        XCTAssertFalse(mainActive.soundHereTargetsPlayWindow)
        XCTAssertTrue(mainActive.canStop)
        XCTAssertFalse(mainActive.stopTargetsPlayWindow)
        XCTAssertTrue(mainActive.canToggleFullScreen)
        XCTAssertFalse(mainActive.canCloseApp)

        // Play window key with sound off everywhere: Sound with the Screen enabled, Sound Here disabled.
        let playActive = playMenuState(facts: playWindowFacts, isPlayWindowActive: true, focusedCard: focusedCard)
        XCTAssertFalse(playActive.canShowHere)
        XCTAssertFalse(playActive.canSoundHere)
        XCTAssertTrue(playActive.canSoundWithScreen)
        XCTAssertTrue(playActive.soundWithScreenTargetsPlayWindow)
        XCTAssertTrue(playActive.canCloseApp)
        XCTAssertTrue(playActive.canStop)
        XCTAssertTrue(playActive.stopTargetsPlayWindow)
    }

    @MainActor
    func testPlayWindowControllerHoldsPillVisibleWhileMenuIsOpenAndArtworkRenders() {
        let controller = PlayWindowController()
        controller.setMenuOpen(true)
        XCTAssertTrue(controller.shouldKeepPillVisible)
        controller.setMenuOpen(false)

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
        let controller = PlayWindowController()
        defer { controller.cancelAutoHide() }
        controller.handleMouseMoved()
        let firstTimer = controller.activeHideTimerIdentity
        XCTAssertNotNil(firstTimer)
        for _ in 0 ..< 100 {
            controller.handleMouseMoved()
        }
        XCTAssertEqual(controller.activeHideTimerIdentity, firstTimer)
        XCTAssertTrue(controller.pillVisible)
    }

    func testPlayWindowDefaultSizeClampsTo85PercentPreserving16By9AndFloor() {
        // Large display: stays at exact 1280 × 720.
        XCTAssertEqual(
            playWindowDefaultSize(availableFrame: CGRect(x: 0, y: 0, width: 2560, height: 1440)),
            CGSize(width: 1280, height: 720)
        )
        // Compact MacBook display (1280 × 800): clamped to 85% width (1088) × 612 (16:9).
        XCTAssertEqual(
            playWindowDefaultSize(availableFrame: CGRect(x: 0, y: 0, width: 1280, height: 800)),
            CGSize(width: 1088, height: 612)
        )
        // Tiny screen: floored at 480 × 270.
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
}
