// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishEngine
import XCTest
@testable import Dish

final class MultiProtocolAndPlayOverlayTests: XCTestCase {

    func testCustomConnectionDefaultsToAutoDetectWithoutProtocolPickerWall() {
        let visual = customConnectionFormVisual(proto: .auto, draftAddress: "192.168.1.20", isSubmitting: false)
        XCTAssertTrue(visual.canSubmit)
        XCTAssertEqual(visual.autoLabel, "Auto")
        XCTAssertEqual(visual.moonlightLabel, "Sunshine / Apollo")
        XCTAssertEqual(visual.punktfunkLabel, "Punktfunk")
        XCTAssertTrue(visual.defaultPortHint.contains("Satellite"))
        XCTAssertTrue(visual.defaultPortHint.contains("Punktfunk"))

        let err = customConnectionErrorText(.unreachable(host: "10.0.0.9", proto: .auto, detail: ""))
        XCTAssertEqual(err, "No PC answered at 10.0.0.9. Check that it is running on the same network.")
    }

    func testMoonlightHostPromotedToFirstClassHomePlayCardAndWakePcOnOffline() {
        let apolloOnline = ConnectionSummary(
            id: "moonlight:apollo-1",
            name: "Den PC",
            address: "192.168.1.20",
            live: .ready,
            boundSlotId: nil,
            kind: .moonlight,
            vendor: .apollo,
            macAddress: "AA:BB:CC:DD:EE:FF"
        )
        let apolloOffline = ConnectionSummary(
            id: "moonlight:apollo-2",
            name: "Loft PC",
            address: "192.168.1.21",
            live: .saved,
            boundSlotId: nil,
            kind: .moonlight,
            vendor: .vibepollo,
            macAddress: "11:22:33:44:55:66"
        )
        let apps: [String: [MoonlightApp]] = [
            "moonlight:apollo-1": [MoonlightApp(id: "1", title: "Desktop"), MoonlightApp(id: "2", title: "Hades II")],
            "moonlight:apollo-2": [MoonlightApp(id: "1", title: "Desktop")]
        ]
        let cards = homePlayCards(
            connections: [apolloOnline, apolloOffline],
            snapshots: [:],
            rememberedGrants: [:],
            playWindowOpenConnectionId: nil,
            heldViewerTagHex: nil,
            moonlightApps: apps
        )
        XCTAssertEqual(cards.count, 2)
        // Online Apollo card: honest capabilities (no standalone Sound here) + 2 app tiles
        XCTAssertEqual(cards[0].name, "Den PC")
        XCTAssertNil(cards[0].visual.soundButton)
        XCTAssertEqual(cards[0].visual.tiles.map(\.name), ["Desktop", "Hades II"])
        XCTAssertFalse(cards[0].visual.tiles[0].isDisabled)

        // Offline Vibepollo card with MAC: prominent Wake PC button + Wake-and-Play enabled tile!
        XCTAssertEqual(cards[1].visual.pcFix?.title, "Wake PC")
        XCTAssertEqual(cards[1].visual.pcFix?.prominent, true)
        XCTAssertEqual(cards[1].commandSpec.pcFix, .wakePc)
        XCTAssertFalse(cards[1].visual.tiles[0].isDisabled, "Offline tile with known MAC stays enabled for Wake-and-Play")
    }

    func testPlayCommandOverlayTopBarSoundBadgeForceCloseSubstitutionAndFullHud() {
        var facts = PlayWindowFacts(
            isOpen: true,
            connectionId: "mid:den",
            pcName: "Den PC",
            appId: "steam",
            appName: "Steam Big Picture",
            isDesktop: false,
            hasFirstPicture: true,
            stillRunningAppId: "steam",
            stillRunningAppName: "Steam Big Picture",
            audioRoute: .off,
            audioOn: .none,
            hostSoundSupported: true,
            telemetry: ScreenMediaTelemetry(
                width: 2560,
                height: 1440,
                fps: 120,
                bitsPerSecond: 35_000_000,
                lossPercent: 6.2,
                codec: .av1,
                audioState: .soundOff
            ),
            sessionMode: .game
        )
        let state = playWindowState(facts: facts, isFullScreen: false)
        // D-96 top-bar sound badge shown when muted
        XCTAssertEqual(state.topBarSoundBadge?.text, "Sound off")
        // D-96 Force close replaces Close app in place (never both side by side)
        XCTAssertTrue(state.canForceClose)
        XCTAssertFalse(state.canCloseApp)
        // D-102 congestion hint when loss > 5%
        XCTAssertNotNil(state.congestionHint)
        XCTAssertEqual(state.lowerBitrateTitle, "Lower bitrate")

        // Sound on this Mac -> top-bar sound badge disappears cleanly
        facts.audioRoute = .picture
        facts.audioOn = .selfDevice
        facts.stillRunningAppId = nil
        facts.stillRunningAppName = nil
        let cleanState = playWindowState(facts: facts, isFullScreen: false)
        XCTAssertNil(cleanState.topBarSoundBadge)
        XCTAssertTrue(cleanState.canCloseApp)
        XCTAssertFalse(cleanState.canForceClose)
    }

    func testPlayTelemetryThreeModeFullHud() throws {
        let telemetry = ScreenMediaTelemetry(
            width: 2560,
            height: 1440,
            fps: 120,
            bitsPerSecond: 35_000_000,
            lossPercent: 0.5,
            codec: .av1,
            audioState: .soundOn
        )
        let perStage = ScreenTelemetrySnapshot(
            captureUs: 1200,
            encodeUs: 2400,
            networkRttUs: 1800,
            clientDecodeUs: 1500,
            hdr: .hdr10,
            displayMode: .virtualDriverEncode,
            strategyActive: .virtualDriverEncode,
            soundStrategyActive: .virtualSink,
            renderUs: 700,
            framesDropped: 2,
            encoderName: "NVENC AV1"
        )
        XCTAssertNil(playTelemetryHudLeafState(mode: .off, telemetry: telemetry, perStage: perStage))
        let compact = try XCTUnwrap(playTelemetryHudLeafState(mode: .compact, telemetry: telemetry, perStage: perStage))
        let full = try XCTUnwrap(playTelemetryHudLeafState(mode: .full, telemetry: telemetry, perStage: perStage))
        XCTAssertGreaterThan(full.lines.count, compact.lines.count)
        XCTAssertTrue(full.lines.joined(separator: " ").contains("NVENC AV1"))
        XCTAssertTrue(full.lines.joined(separator: " ").contains("cap 1.2 ms"))
        XCTAssertTrue(full.lines.joined(separator: " ").contains("drop 2"))
    }

    func testVendorAccurateMoonlightPairingCopyAndFastTrackOnboarding() {
        let host = MoonlightHost(name: "Den PC", address: "192.168.1.20", uniqueId: "a1", vendor: .apollo)
        let prompt = MoonlightPinPrompt(host: host, pin: "4821")
        let card = pinCard(on: host.id, prompt)
        XCTAssertEqual(card?.prompt, "Enter 4821 in Apollo on Den PC.")
        XCTAssertEqual(card?.webUiUrl?.absoluteString, "https://192.168.1.20:47990")

        let step1 = fastTrackOnboardingStep(pairedConnections: [], discoveredConnections: [], slots: [])
        XCTAssertEqual(
            step1,
            .findYourPc(
                title: "Find your PC",
                subtitle: "Dish is scanning your local network for ready PCs.",
                discoveredCount: 0
            )
        )
        let readyPc = ConnectionSummary(id: "mid:1", name: "Den PC", address: "192.168.1.20", live: .connected, boundSlotId: nil)
        let unpairedPc = ConnectionSummary(id: "mid:2", name: "Attic PC", live: .saved, boundSlotId: nil, record: .unpaired)
        XCTAssertEqual(fastTrackOnboardingStep(pairedConnections: [unpairedPc], discoveredConnections: [], slots: []), step1)
        let step2 = fastTrackOnboardingStep(pairedConnections: [unpairedPc, readyPc], discoveredConnections: [], slots: [])
        XCTAssertEqual(
            step2,
            .readyToGo(title: "Ready to go", primaryAction: "Start playing", secondaryAction: "Add a Controller", pcId: "mid:1")
        )

        let udpDiag = StreamDiagnosticMappers.udpMediaBlocked(pcName: "Den PC", mediaPort: 9880)
        XCTAssertTrue(udpDiag.message.contains("9880"))
        XCTAssertEqual(udpDiag.action, .checkConnection)
    }
}
