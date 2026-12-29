// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishEngine
import XCTest
@testable import Dish

final class PlayAudioStreamMappersTests: XCTestCase {

    func testSatelliteAudioStreamLiveFactsAndLocalMuteBadge() {
        var facts = PlayWindowFacts(
            isOpen: true,
            connectionId: "mid:den",
            pcName: "Den",
            appId: "game-1",
            appName: "Hades II",
            isDesktop: false,
            hasFirstPicture: true,
            audioRoute: .picture,
            audioOn: .selfDevice,
            hostSoundSupported: true,
            audioStream: PlayAudioStreamFacts(
                receivingSound: true,
                locallyMuted: false,
                channels: 6,
                bitrateKbps: 256,
                activeStrategy: .virtualSink,
                strategyLockedByHost: false,
                hostPeriodMs: 5.0
            )
        )
        let telemetry = ScreenMediaTelemetry(
            audioHealth: ScreenAudioHealthSnapshot(
                isPlaying: true,
                channels: 6,
                queuedFrames: 480,
                targetFrames: 480,
                underruns: 0,
                locallyMuted: false
            )
        )
        let rows = playAudioStreamLiveFacts(facts: facts, telemetry: telemetry)
        XCTAssertEqual(rows.first(where: { $0.id == "status" })?.value, "Playing on this Mac")
        XCTAssertEqual(rows.first(where: { $0.id == "format" })?.value, "Opus · 48 kHz · 5 ms · 5.1 · 256 kbps")
        XCTAssertEqual(rows.first(where: { $0.id == "capture" })?.value, "Virtual sound · 5 ms")
        XCTAssertEqual(rows.first(where: { $0.id == "buffer" })?.value, "10 ms (target 10 ms)")
        XCTAssertEqual(rows.first(where: { $0.id == "underruns" })?.value, "0")

        facts.audioStream.locallyMuted = true
        let mutedState = playWindowState(facts: facts, isFullScreen: false)
        XCTAssertEqual(mutedState.topBarSoundBadge?.text, "Muted on this Mac")
    }

    func testSoundStrategyLiveReconfigureAndBitrateGuide() {
        let prev = StreamQuickSettings()
        var next = prev
        next.soundStrategy = .virtualSink
        XCTAssertEqual(StreamQuickSettings.liveReconfigurePath(from: prev, to: next, isMoonlight: false), .fastPath1Atomic)
        XCTAssertEqual(next.wirePayload.soundStrategy, "virtual_sink")

        let range = StreamQuickSettings.estimateSatelliteAutoBitrateRange(
            width: 3840,
            height: 2160,
            fps: 60,
            codec: .hevc,
            av1Supported: true,
            hevcSupported: true
        )
        XCTAssertEqual(range.floorMbps, 2)
        XCTAssertEqual(range.startMbps, 55)
        XCTAssertEqual(range.ceilingMbps, 150)

        let guide = streamBitrateGuideVisual(
            effectiveSettings: StreamQuickSettings(),
            displayMetrics: ScreenDisplayMetrics(width: 2560, height: 1440, refreshHz: 120, supportsHdr10: false),
            gate: .unrestricted
        )
        XCTAssertTrue(guide.explanation.contains("2 to"))
        XCTAssertEqual(guide.guideLines.count, 11)
    }

    func testAudioOnOtherDeviceClearsRouteChoiceAndOffersBringSoundHere() {
        let facts = PlayWindowFacts(
            isOpen: true,
            connectionId: "mid:den",
            pcName: "Den",
            audioRoute: .device,
            audioOn: .other,
            hostSoundSupported: true,
            audioStream: PlayAudioStreamFacts(receivingSound: false)
        )
        let visual = playAudioStreamVisual(facts: facts)
        XCTAssertNil(visual.routeChoice, "M-08: audioOn == .other must leave With the screen / Off unselected")
        XCTAssertEqual(visual.reclaimSoundActionTitle, "Bring sound here")
    }

    func testMoonlightAudioStreamVisualHidesSatelliteControlsAndEnablesLocalMute() {
        let facts = PlayWindowFacts(
            isOpen: true,
            connectionId: "moonlight:den",
            pcName: "Den",
            audioRoute: .picture,
            audioOn: .selfDevice,
            hostSoundSupported: true,
            isMoonlight: true,
            audioStream: PlayAudioStreamFacts(receivingSound: true, locallyMuted: false)
        )
        let visual = playAudioStreamVisual(facts: facts)
        XCTAssertTrue(visual.isMoonlight)
        XCTAssertTrue(visual.receivingSound)
        XCTAssertNil(visual.reclaimSoundActionTitle)
        let rows = playAudioStreamLiveFacts(facts: facts, telemetry: ScreenMediaTelemetry())
        XCTAssertFalse(rows.contains { $0.id == "capture" }, "Moonlight omits Satellite-only PC capture row")
    }

    func testD110FourLiveRoutesCapturedChannelsMismatchPcm16AndContrastFallback() {
        let facts = PlayWindowFacts(
            isOpen: true,
            connectionId: "mid:den",
            pcName: "Den",
            audioRoute: .picture,
            audioOn: .selfDevice,
            hostSoundSupported: true,
            quickSettings: StreamQuickSettings(soundFormat: .surround71),
            audioStream: PlayAudioStreamFacts(
                receivingSound: true,
                locallyMuted: false,
                channels: 8,
                capturedChannels: 2,
                isPcm16: true,
                outputDeviceName: "USB DAC",
                outputDeviceMaxChannels: 8,
                localBufferFrames: 240,
                supportsDualAudioRoute: true,
                audioRouteV8: .pcOnly
            )
        )
        let visual = playAudioStreamVisual(facts: facts)
        XCTAssertEqual(visual.routeOptions.map(\.value), [.withScreen, .hereAndPc, .pcOnly, .off])
        XCTAssertEqual(visual.routeOptions.map(\.label), ["This Mac only", "Here + PC speakers", "PC speakers only", "Off"])
        XCTAssertEqual(visual.routeChoice, .pcOnly)
        XCTAssertEqual(
            visual.capturedMismatchBanner,
            "PC is capturing Stereo (2.0) from its current speakers. Switch to Virtual sound for 7.1 surround."
        )
        let rows = playAudioStreamLiveFacts(facts: facts, telemetry: ScreenMediaTelemetry())
        XCTAssertEqual(rows.first { $0.id == "format" }?.value, "PCM16 · 48 kHz · 5 ms · 7.1")
        XCTAssertEqual(rows.first { $0.id == "outputDevice" }?.value, "USB DAC (7.1)")
        XCTAssertEqual(rows.first { $0.id == "hwBuffer" }?.value, "5 ms (240 frames)")
        XCTAssertEqual(visual.saveForPcLabel, "Save audio for this PC")
        XCTAssertEqual(visual.resetLabel, "Reset audio to default")
    }

    func testAudioOverrideResetVisibilityAndArtworkContrastMonogram() {
        let autoWithSavedOverride = PlayWindowFacts(
            isOpen: true,
            connectionId: "mid:den",
            pcName: "Den",
            appId: "hades",
            isDesktop: false,
            quickSettings: StreamQuickSettings(soundFormat: .auto, soundStrategy: .auto),
            audioStream: PlayAudioStreamFacts(hasSavedAudioOverride: true)
        )
        let overrideVisual = playAudioStreamVisual(facts: autoWithSavedOverride)
        XCTAssertEqual(overrideVisual.saveForGameLabel, "Save audio for this game")
        XCTAssertEqual(overrideVisual.saveForPcLabel, "Save audio for this PC")
        XCTAssertEqual(overrideVisual.resetLabel, "Reset audio to default")
        XCTAssertTrue(overrideVisual.hasCustomAudioSettings, "B-13: Reset stays enabled when a saved audio override exists")

        // DRIFT-008 & N-01: DishFramedArtworkView contrast fix for Light + Increase Contrast.
        XCTAssertEqual(framedArtworkForegroundColors(increasedContrast: true).symbol, DishTheme.onSurface)
        XCTAssertEqual(framedArtworkForegroundColors(increasedContrast: false).symbol, DishTheme.artOnScrim)
        XCTAssertEqual(framedArtworkForegroundColors(increasedContrast: false).monogram, DishTheme.artOnScrim)
    }
}
