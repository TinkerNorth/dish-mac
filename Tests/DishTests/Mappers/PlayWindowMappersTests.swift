// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishEngine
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
        XCTAssertEqual(windowed.pillStatus?.text, "Sound off")
        XCTAssertTrue(windowed.keepPillVisible)
        XCTAssertTrue(windowed.showsSoundHere)
        XCTAssertEqual(windowed.soundHereTitle, "Sound Here")
        XCTAssertEqual(windowed.fullScreenTitle, "Full Screen")
        XCTAssertEqual(windowed.closeAppTitle, "Close App")
        XCTAssertTrue(windowed.canCloseApp)
        XCTAssertEqual(windowed.pictureFigures, "1920 × 1080 · 60 fps · 12 ms")

        let fullScreen = playWindowState(facts: facts, isFullScreen: true)
        XCTAssertEqual(fullScreen.fullScreenTitle, "Exit Full Screen")
    }

    func testDesktopPlayWindowUsesPcNameAndCannotCloseDesktop() {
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
        XCTAssertEqual(state.windowTitle, "Den")
        XCTAssertNil(state.pillStatus)
        XCTAssertFalse(state.keepPillVisible)
        XCTAssertFalse(state.showsSoundHere)
        XCTAssertFalse(state.canCloseApp)
        XCTAssertNil(state.closeConfirm)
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
