// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.
//
// Tests for canonical 11-stop bitrate ladder (D-105), Protocol 8 multi-stream
// join/roster/display mappers (D-106), unified Play destination nativeDish dedup
// and Cast companion remote (D-109), and Virtual Keyboard popover mapper (M-10).

import DishCore
import DishEngine
import XCTest
@testable import Dish

final class MultiStreamAndCastMappersTests: XCTestCase {

    func testCanonicalElevenStopBitrateLadderAndLosslessLegacyPreservation() {
        XCTAssertEqual(
            canonicalBitratePresetsKbps,
            [0, 5000, 10000, 20000, 35000, 50000, 80000, 100_000, 150_000, 200_000, 250_000]
        )
        let legacyOptions = streamQuickSettingsVisual(
            StreamQuickSettings(maxBitrateKbps: 120_000),
            words: .app
        ).bitrateOptions
        XCTAssertEqual(legacyOptions.count, 12, "11 canonical stops plus 1 preserved legacy saved option")
        XCTAssertEqual(legacyOptions.first { $0.value == 120_000 }?.label, "120 Mbps (Saved)")

        let canonicalOptions = streamQuickSettingsVisual(
            StreamQuickSettings(maxBitrateKbps: 150_000),
            words: .app
        ).bitrateOptions
        XCTAssertEqual(canonicalOptions.count, 11)
        XCTAssertEqual(canonicalOptions.first { $0.value == 150_000 }?.label, "150 Mbps")
    }

    func testPlayDestinationNativeDishDeduplicationAndCastBlocked() {
        let tvWithNative = ScreenTarget(
            id: "cast:living",
            kind: "cast",
            name: "Living Room TV",
            model: "Google TV",
            capabilityTier: "android-tv",
            nativeDish: NativeDishTargetInfo(deviceId: "atv-1", name: "Living Room TV", online: true, platform: "Android TV")
        )
        let castOnly = ScreenTarget(
            id: "cast:bedroom",
            kind: "cast",
            name: "Bedroom Chromecast",
            model: "Chromecast",
            capabilityTier: "cast-os"
        )
        let visual = playDestinationVisual(
            targets: [tvWithNative, castOnly],
            selectedTargetId: nil,
            searching: false,
            castBlocked: false
        )
        XCTAssertTrue(visual.thisMacOption.isSelected)
        XCTAssertEqual(visual.dishOnTvOptions.count, 1)
        XCTAssertEqual(visual.dishOnTvOptions[0].badgeText, "Native Dish")
        XCTAssertEqual(visual.chromecastOptions.map(\.id), ["cast:bedroom"])
        XCTAssertEqual(visual.hiddenWebCastOptions.map(\.targetId), ["cast:living"])
        XCTAssertEqual(visual.advancedWebCastToggleLabel, "Show web Cast for Living Room TV (advanced)")

        let blocked = playDestinationVisual(targets: [castOnly], selectedTargetId: nil, searching: false, castBlocked: true)
        XCTAssertNotNil(blocked.castBlockedNote)
        XCTAssertTrue(blocked.chromecastOptions[0].isDisabled)

        let selectedNative = playDestinationVisual(
            targets: [tvWithNative],
            selectedTargetId: "cast:living",
            searching: false,
            castBlocked: false
        )
        XCTAssertTrue(selectedNative.dishOnTvOptions[0].isSelected, "Selecting target.id highlights Dish on TV")
        XCTAssertFalse(selectedNative.hiddenWebCastOptions[0].isSelected)
    }

    func testCastCompanionVisualRoutesAudioOverlayAndSwitchApps() {
        let state = ScreenStateResponse(
            epoch: 3,
            apps: [
                ScreenApp(id: "desktop", kind: .desktop, name: "Desktop"),
                ScreenApp(id: "hades", kind: .game, name: "Hades II", running: true)
            ],
            app: ScreenCurrentApp(id: "hades", state: .running),
            video: .cast(target: "cast:tv1", name: "Living Room TV", sentBy: .selfDevice),
            audio: ScreenAudioState(on: .selfDevice, route: .device)
        )
        let snapshot = PcScreenSnapshot(connectionId: "mid:den", state: state, castOverlayMode: .pinned)
        let visual = castCompanionVisual(targetName: "Living Room TV", snapshot: snapshot, boundControllerCount: 2)
        XCTAssertEqual(visual.title, "Playing on Living Room TV")
        XCTAssertEqual(visual.appName, "Hades II")
        XCTAssertEqual(visual.audioChoice, .thisMac)
        XCTAssertEqual(visual.overlayMode, .pinned)
        XCTAssertEqual(visual.boundControllersText, "2 controllers bound")
        XCTAssertEqual(visual.closeAppTitle, "Close app")
        XCTAssertEqual(visual.switchApps.count, 2)
    }

    func testMultiStreamJoinPromptCopyAndTakeOver() {
        let prompt = MultiStreamJoinPrompt(
            connectionId: "mid:den",
            pcName: "Den PC",
            appId: "hades",
            activeDisplayId: "disp-1",
            activeDisplayName: "Display 1",
            canCreateVirtual: true,
            canTakeOver: true,
            activeStreams: 1,
            maxStreams: 4,
            hasBoundGamepad: true,
            anotherScreenInteractive: true
        )
        let join = multiStreamJoinVisual(prompt: prompt)
        XCTAssertEqual(join.watchTogetherTitle, "Join stream")
        XCTAssertEqual(join.ownVirtualTitle, "Start new screen")
        XCTAssertNotNil(join.gamepadNote)
        XCTAssertNotNil(join.windowsFocusNote)
        XCTAssertTrue(join.canTakeOver)
    }

    func testMultiStreamJoinPromptPhysicalMonitorsAndUnavailableReason() {
        let prompt = MultiStreamJoinPrompt(
            connectionId: "mid:den",
            pcName: "Den PC",
            appId: "hades",
            activeDisplayId: "disp-1",
            activeDisplayName: "Display 1",
            canCreateVirtual: false,
            canTakeOver: false,
            activeStreams: 1,
            maxStreams: 4,
            hasBoundGamepad: false,
            anotherScreenInteractive: false,
            unusedPhysicalDisplays: [
                MultiStreamDisplayDto(id: "disp-2", name: "Studio Display", isVirtual: false, width: 2560, height: 1440)
            ],
            virtualUnavailableReason: "driver_not_installed",
            callerRole: .guest,
            activeViewerCount: 1
        )
        let guestJoin = multiStreamJoinVisual(prompt: prompt)
        XCTAssertEqual(guestJoin.unusedPhysicalOptions.map(\.id), ["disp-2"])
        XCTAssertEqual(guestJoin.unusedPhysicalOptions.first?.title, "Start on Studio Display")
        XCTAssertEqual(
            guestJoin.virtualUnavailableNote,
            "Install the virtual display driver in Satellite to open a new screen."
        )
        XCTAssertFalse(guestJoin.canTakeOver)
    }

    func testMultiStreamInputPolicyBadgeAndAdminRoster() {
        let facts = PlayWindowFacts(
            isOpen: true,
            connectionId: "mid:den",
            pcName: "Den PC",
            inputControlMode: .gamepadOnly,
            playerSlot: 2,
            activeDisplayId: "disp-1",
            displays: [
                MultiStreamDisplayDto(id: "disp-1", name: "Display 1", width: 2560, height: 1440),
                MultiStreamDisplayDto(id: "vdd-1", name: "Virtual Display 1", isVirtual: true, width: 1920, height: 1080)
            ],
            roster: [
                MultiStreamRosterEntryDto(streamId: 1, deviceName: "MacBook", isSelf: true, isAdmin: true, inputMode: .interactive),
                MultiStreamRosterEntryDto(streamId: 2, deviceName: "Living Room TV", isSelf: false, isAdmin: false, inputMode: .viewOnly)
            ],
            panicMuteActive: true
        )
        let badge = playInputPolicyBadge(facts: facts)
        XCTAssertEqual(badge?.text, "Gamepad only · P2")
        XCTAssertEqual(playDisplaySwitchItems(facts: facts).count, 2)

        let roster = multiStreamRosterVisual(facts: facts)
        XCTAssertEqual(roster.rows.count, 2)
        XCTAssertFalse(roster.rows[0].canManage)
        XCTAssertTrue(roster.rows[1].canManage)
        XCTAssertEqual(roster.rows[1].nextPolicyMode, .gamepadOnly)
        XCTAssertEqual(roster.panicMuteTitle, "Resume guest input")
    }

    func testVirtualKeyboardVisualTogglesModifiersAndFunctionKeys() {
        let letters = playVirtualKeyboardVisual(activeModifiers: [.leftControl, .leftShift], showingFunctionKeys: false)
        XCTAssertEqual(letters.rows.count, 4)
        XCTAssertEqual(letters.modeToggleLabel, "F1 to F12")
        XCTAssertTrue(letters.modifiers.first { $0.id == "ctrl" }?.isActive == true)

        let fnKeys = playVirtualKeyboardVisual(activeModifiers: [], showingFunctionKeys: true)
        XCTAssertEqual(fnKeys.rows.count, 2)
        XCTAssertEqual(fnKeys.modeToggleLabel, "ABC")
    }

    func testCanonicalReasonMappingsAndElevenStopBitrateGuide() {
        // B-10: Canonical ERR-WIRE-06 reason enums never leak raw wire tokens.
        for code in [
            "driver_unhealthy", "limit_reached", "os_unsupported", "single_display_only",
            "VIRTUAL_DISPLAY_DRIVER_UNAVAILABLE", "SESSION_STARTED_BY_OTHER", "unknown_future_code"
        ] {
            let text = multiStreamUnavailableText(reason: code)
            XCTAssertNotNil(text)
            XCTAssertNotEqual(text, code, "ERR-WIRE-06: must never leak raw wire code \(code)")
        }

        // B-12: Canonical 11-stop Bitrate Guide (Auto + 10 stops from 5 to 250 Mbps).
        let guide = streamBitrateGuideVisual(
            effectiveSettings: StreamQuickSettings(),
            displayMetrics: ScreenDisplayMetrics(),
            gate: .unrestricted
        )
        XCTAssertEqual(guide.guideLines.count, 11)
        XCTAssertTrue(guide.guideLines.first?.hasPrefix("Auto:") == true)
        XCTAssertTrue(guide.guideLines.last?.hasPrefix("250 Mbps:") == true)
    }
}
