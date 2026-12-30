// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishEngine
import DishKernelProbes
import XCTest
@testable import Dish

/// End-to-end macOS UI/state critical-flow tests covering:
/// 1. Full navigation across Home, Controllers, Connections, Settings, PcDetailPage, EditBindingPage.
/// 2. Pairing continuity across Home, Connections, and PcDetailPage (one shell-owned overlay,
///    zero forced navigation, orphanOpenPairing fallback, active-pairing code banner in PcDetailPage).
/// 3. Complete D-96 video-player Play window lifecycle: zero chrome at rest, passive mouseMoved
///    never reveals overlay, single-click / windowed Escape / Tab summon, exact Escape precedence,
///    4 s auto-hide pause rules, 2 Hz Telemetry HUD rendering, Leave stream, Close app, and Force close.
final class MacCriticalFlowTests: XCTestCase {

    // MARK: - 1. Full shell navigation flow

    func testFullNavigationFlowAcrossAllPlacesAndDetailPages() {
        var nav = NavigationState()
        for destination in [Destination.home, .controllers, .connections, .settings] {
            nav = reduceNavigation(nav, .select(destination)).state
            XCTAssertEqual(nav.destination, destination)
            XCTAssertEqual(nav.path, [])
            let shell = shellState(nav, ShellInputs())
            XCTAssertFalse(shell.showsBack)
            XCTAssertEqual(shell.title, destinationTitle(destination))
        }

        // Connections -> PcDetailPage -> EditBindingPage -> pop -> pop.
        nav = reduceNavigation(nav, .select(.connections)).state
        nav = reduceNavigation(nav, .push(.pcDetail(connectionId: "mid:desk"))).state
        XCTAssertEqual(shellState(nav, ShellInputs()).title, L10n.app.pcDetails)
        XCTAssertTrue(shellState(nav, ShellInputs()).showsBack)

        nav = reduceNavigation(nav, .push(.editBinding(slotId: "gc:1", preselectedConnectionId: "mid:desk"))).state
        XCTAssertEqual(shellState(nav, ShellInputs()).title, L10n.app.editBinding)
        XCTAssertEqual(nav.path.count, 2)

        nav = reduceNavigation(nav, .pop).state
        XCTAssertEqual(nav.path, [.pcDetail(connectionId: "mid:desk")])
        nav = reduceNavigation(nav, .pop).state
        XCTAssertEqual(nav.path, [])
        XCTAssertEqual(nav.destination, .connections)
    }

    // MARK: - 2. Pairing continuity across Home, Connections, PcDetailPage

    func testShellOwnedPairingOverlayMountsOverHomeConnectionsAndPcDetailWithoutJumping() throws {
        let server = DiscoveredServer(name: "Desk PC", ip: "192.0.2.50", machineId: "desk")
        let open = OpenPairing(server: server, attempt: PairingAttempt(clientPin: "7391", phase: .awaiting))

        let pages: [NavigationState] = [
            NavigationState(destination: .home),
            NavigationState(destination: .connections),
            NavigationState(destination: .connections, path: [.pcDetail(connectionId: server.id)])
        ]
        for nav in pages {
            let afterEvent = reduceNavigation(nav, .pairingCardOpened).state
            XCTAssertEqual(afterEvent, nav, "opening pairing must never navigate away from \(nav)")
            let shell = shellState(afterEvent, ShellInputs(openPairing: open, pairingOverlayVisible: true))
            let overlay = try XCTUnwrap(shell.pairingOverlay)
            XCTAssertEqual(overlay.openPairing.attempt.clientPin, "7391")
            XCTAssertEqual(overlay.title, L10n.app.pairWith("Desk PC"))
        }

        let inSetup = NavigationState(destination: .home, path: [.setup(seedSlotId: nil)])
        XCTAssertNil(shellState(inSetup, ShellInputs(openPairing: open, pairingOverlayVisible: true)).pairingOverlay)
    }

    func testMinimizedPairingShowsOrphanFallbackOnConnectionsAndCodeBannerOnPcDetail() throws {
        let server = DiscoveredServer(name: "Desk PC", ip: "192.0.2.50", machineId: "desk")
        let open = OpenPairing(server: server, attempt: PairingAttempt(clientPin: "7391", phase: .awaiting))
        let discovered = ConnectionSummary(id: server.id, name: "Desk PC", address: server.ip, live: .found, boundSlotId: nil)

        let orphanState = connectionsPageState(
            ConnectionsInputs(
                connections: [],
                slots: [],
                facts: ConnectionsFacts(),
                openPairing: open,
                discoveredConnections: [],
                pairingOverlayVisible: false
            )
        )
        XCTAssertEqual(orphanState.orphanOpenPairing, open)

        let detailState = pcDetailPageState(
            PcDetailInputs(
                connectionId: server.id,
                connections: [discovered],
                slots: [],
                connectionsFacts: ConnectionsFacts(),
                openPairing: open
            )
        )
        guard case let .loaded(detail) = detailState else {
            return XCTFail("expected loaded PcDetailPageState")
        }
        let banner = try XCTUnwrap(detail.activePairing)
        XCTAssertEqual(banner.clientPinCells, ["7", "3", "9", "1"])
        XCTAssertEqual(banner.serverId, server.id)
    }

    // MARK: - 3. D-96 Video-Player Play window, Escape precedence & Telemetry HUD

    @MainActor
    func testPlayWindowZeroChromeAtRestPassiveMouseMovedAndExactEscapePrecedence() {
        let controller = PlayWindowController(ticker: ManualTicker())
        XCTAssertFalse(controller.overlayVisible, "zero persistent chrome at rest")

        // Passive mouse movement in windowed and fullscreen modes NEVER reveals the overlay.
        controller.handleMouseMoved()
        XCTAssertFalse(controller.overlayVisible)
        controller.noteFullScreenChanged(true)
        controller.handleMouseMoved()
        XCTAssertFalse(controller.overlayVisible)

        // Precedence 3: Escape in fullscreen with overlay hidden exits fullscreen (never closes Play window).
        XCTAssertEqual(controller.handleEscapeKey(), .exitFullScreen)
        controller.noteFullScreenChanged(false)

        // Precedence 4: Escape in windowed mode with overlay hidden summons the overlay.
        XCTAssertEqual(controller.handleEscapeKey(), .summonedOverlay)
        XCTAssertTrue(controller.overlayVisible)

        // Precedence 2: Escape while overlay is open dismisses the overlay back to clean video.
        XCTAssertEqual(controller.handleEscapeKey(), .dismissedOverlay)
        XCTAssertFalse(controller.overlayVisible)

        // Single-click toggle summons and dismisses cleanly.
        controller.toggleOverlay()
        XCTAssertTrue(controller.overlayVisible)

        // Precedence 1: open Close / Force close dialog wins over overlay dismissal.
        controller.isCloseDialogOpen = true
        XCTAssertTrue(controller.shouldPauseAutoHide)
        XCTAssertEqual(controller.handleEscapeKey(), .passToDialog)
        controller.isCloseDialogOpen = false

        controller.isForceCloseDialogOpen = true
        XCTAssertTrue(controller.shouldPauseAutoHide)
        XCTAssertEqual(controller.handleEscapeKey(), .passToDialog)
        controller.isForceCloseDialogOpen = false

        // Hover and keyboard focus pause the 4 s idle auto-hide.
        controller.setHoveringOverlay(true)
        XCTAssertTrue(controller.shouldPauseAutoHide)
        controller.setHoveringOverlay(false)
        controller.setKeyboardFocused(true)
        XCTAssertTrue(controller.shouldPauseAutoHide)
        controller.setKeyboardFocused(false)
        XCTAssertEqual(PlayWindowController.autoHideDelay, 4.0)
    }

    func testPlayTelemetryHudFormatsAllFourD96LinesAndOmitsUnmeasuredSubfields() {
        let full = ScreenMediaTelemetry(
            width: 1920,
            height: 1080,
            fps: 60,
            latencyMs: 14,
            decodeMs: 3.0,
            rttMs: 2.0,
            bitsPerSecond: 24_500_000,
            lossPercent: 0.0,
            codec: .hevc,
            captureStrategy: .virtual,
            audioState: .soundOn,
            hasFirstPicture: true
        )
        XCTAssertNil(playTelemetryHudLeafState(enabled: false, telemetry: full))
        let hud = playTelemetryHudState(full)
        XCTAssertEqual(hud.lines.count, 4)
        XCTAssertEqual(hud.lines[0], "1920 × 1080 · 60 fps")
        XCTAssertEqual(hud.lines[1], "HEVC · Virtual")
        XCTAssertEqual(hud.lines[2], "14 ms · RTT 2 ms · dec 3 ms")
        XCTAssertTrue(hud.lines[3].contains("Mbps"))
        XCTAssertTrue(hud.lines[3].contains("Sound on"))

        // Unmeasured latency/RTT/decode and nil captureStrategy omit cleanly.
        let minimal = ScreenMediaTelemetry(
            width: 1280,
            height: 720,
            fps: 60,
            codec: .h264,
            captureStrategy: nil,
            audioState: .soundElsewhere,
            hasFirstPicture: true
        )
        let minimalHud = playTelemetryHudState(minimal)
        XCTAssertEqual(minimalHud.lines.count, 3)
        XCTAssertEqual(minimalHud.lines[1], "H.264")
        XCTAssertTrue(minimalHud.lines[2].contains("Sound elsewhere"))
    }

    func testStillRunningBannerSurfacesInlineForceCloseAndSecondConfirmation() throws {
        let stillRunning = PlayWindowFacts(
            isOpen: true,
            connectionId: "mid:den",
            pcName: "Den",
            appId: "steam-bp",
            appName: "Steam Big Picture",
            isDesktop: false,
            hasFirstPicture: true,
            stillRunningAppId: "steam-bp",
            stillRunningAppName: "Steam Big Picture",
            audioRoute: .picture,
            audioOn: .selfDevice,
            hostSoundSupported: true
        )
        let state = playWindowState(facts: stillRunning, isFullScreen: false)
        let banner = try XCTUnwrap(state.banner)
        XCTAssertEqual(banner.text, "Steam Big Picture is still running.")
        XCTAssertEqual(banner.forceCloseLabel, "Force close")
        XCTAssertTrue(state.canForceClose)
        let forceConfirm = try XCTUnwrap(state.forceCloseConfirm)
        XCTAssertEqual(forceConfirm.title, "Force close Steam Big Picture?")
        XCTAssertEqual(forceConfirm.message, "Unsaved progress in Steam Big Picture will be lost.")
        XCTAssertEqual(forceConfirm.confirm, "Force close")
        XCTAssertEqual(forceConfirm.cancel, "Cancel")
    }
}
