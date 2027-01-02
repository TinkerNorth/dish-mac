// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishEngine
import XCTest
@testable import Dish

/// What the shell draws around every page, from the 4-place navigation state
/// (D-63) and the engine's narrow `ShellChromeFacts` slice.
final class ShellMappersTests: XCTestCase {

    private func inputs(
        wake: WakeState = WakeState(),
        update: UpdateStatus = UpdateStatus(currentVersion: "1.2.3"),
        connections: [ConnectionSummary] = [],
        slots: [ControllerSlot] = [],
        mic: MicIndicatorState = .hidden
    ) -> ShellInputs {
        ShellInputs(
            chrome: ShellChromeFacts(wake: wake, update: update),
            connections: connections,
            slots: slots,
            mic: mic
        )
    }

    private func available(required: Bool) -> UpdateStatus {
        var update = UpdateStatus(phase: .available, currentVersion: "1.2.3")
        update.required = required
        return update
    }

    func testTheRailListsTheFourDish10DestinationsInOrder() {
        let state = shellState(NavigationState(), inputs())
        XCTAssertEqual(state.top.map(\.label), ["Home", "Controllers", "Connections"])
        XCTAssertEqual(state.footer.map(\.label), ["Settings"])
        XCTAssertEqual(state.top.map(\.glyph) + state.footer.map(\.glyph), [.dish, .pad, .satellite, .gear])
        XCTAssertEqual(state.version, "Dish 1.2.3")
    }

    func testOnlyTheDestinationOnScreenIsActive() {
        let state = shellState(NavigationState(destination: .connections, path: [.diagnostics]), inputs())
        XCTAssertEqual((state.top + state.footer).filter(\.active).map(\.destination), [.connections])
    }

    func testTheTitleIsThePushedPagesOrElseTheDestinations() {
        XCTAssertEqual(pageTitle(NavigationState(destination: .settings, path: [.support])), "Support Dish")
        XCTAssertEqual(pageTitle(NavigationState(destination: .settings, path: [.diagnostics])), "Diagnostics")
        XCTAssertEqual(
            pageTitle(NavigationState(destination: .settings, path: [.diagnostics, .inspector(slotId: "a")])),
            "Controller inspector"
        )
        XCTAssertEqual(pageTitle(NavigationState(destination: .settings, path: [.crashReport])), "Crash report")
        XCTAssertEqual(pageTitle(NavigationState(destination: .settings, path: [.licenses])), "Open source licenses")
        XCTAssertEqual(pageTitle(NavigationState(destination: .controllers, path: [.controller(slotId: "a")])), "Controller details")
        XCTAssertEqual(pageTitle(NavigationState(destination: .home, path: [.editBinding(slotId: "a")])), "Edit binding")
        XCTAssertEqual(pageTitle(NavigationState(destination: .connections, path: [.pcDetail(connectionId: "a")])), "PC details")
        XCTAssertEqual(pageTitle(NavigationState(destination: .controllers, path: [.deadZones(slotId: "a")])), "Dead zones & motion")
        XCTAssertEqual(pageTitle(NavigationState(destination: .controllers, path: [.checkButtons(slotId: "a")])), "Check the buttons")
        let capture = NavigationState(destination: .settings, path: [.helpSupport(deviceKey: "057e:2019")])
        XCTAssertEqual(pageTitle(capture), "Help support this controller")
        if case .note = shellSubline(capture, connections: []) {
            XCTFail("the capture carries the dashboard's line")
        }
    }

    func testTheSetupWalkAndHelpAreTitledAndCarryTheirOwnLines() {
        let walk = NavigationState(destination: .home, path: [.setup(seedSlotId: nil)])
        let help = NavigationState(destination: .settings, path: [.help])
        XCTAssertEqual(pageTitle(walk), "Set up Dish")
        XCTAssertEqual(pageTitle(help), "Help & FAQ")
        XCTAssertEqual(shellSubline(walk, connections: []), .note("Nothing is changed until the last step"))
        XCTAssertEqual(shellSubline(help, connections: []), .note("How Dish works, and what to try when it doesn’t"))
    }

    func testTheRailCarriesTheSetUpActionBetweenItsGroups() {
        XCTAssertEqual(shellState(NavigationState(), inputs()).setUp, "Set up")
    }

    func testTheBackChevronShowsOnlyOverAPushedPage() {
        XCTAssertFalse(shellState(NavigationState(), inputs()).showsBack)
        XCTAssertTrue(shellState(NavigationState(path: [.licenses]), inputs()).showsBack)
    }

    func testSettingsCarriesADotWhileAnUpdateWaits() {
        XCTAssertNil(updateBadge(UpdateStatus(phase: .upToDate)))
        XCTAssertNil(updateBadge(UpdateStatus(phase: .checking)), "checking is silent")
        XCTAssertNil(updateBadge(UpdateStatus(phase: .failed)), "a failure is a Settings matter")
        XCTAssertEqual(updateBadge(available(required: false)), DishTheme.primary)
        XCTAssertEqual(updateBadge(available(required: true)), DishTheme.warning)
        let footer = shellState(NavigationState(), inputs(update: available(required: false))).footer
        XCTAssertEqual(footer.map { $0.badge != nil }, [true], "Settings wears the update dot")
    }

    func testThePillNamesHowFarTheMachineIsHeld() {
        XCTAssertNil(streamingPill(wake: WakeState(reach: .system, streamingSlotCount: 0), connections: []))
        XCTAssertEqual(
            streamingPill(wake: WakeState(reach: .system, streamingSlotCount: 1), connections: [])?.text,
            "Streaming · computer kept awake"
        )
        XCTAssertEqual(
            streamingPill(wake: WakeState(reach: .systemAndDisplay, streamingSlotCount: 2), connections: [])?.text,
            "Streaming · display kept awake"
        )
        XCTAssertEqual(
            streamingPill(wake: WakeState(reach: .none, streamingSlotCount: 1), connections: [])?.text,
            "Streaming"
        )
        let pill = streamingPill(wake: WakeState(reach: .system, streamingSlotCount: 1), connections: [])
        XCTAssertEqual(pill?.configure, "Configure")
        XCTAssertEqual(pill?.configureHelp, "Configure keep-awake")
    }

    func testTheMicChipFollowsTheAppWideWord() throws {
        XCTAssertNil(shellMicChip(.hidden))
        let live = try XCTUnwrap(shellMicChip(.live))
        XCTAssertEqual(live, MicChipState(text: "Mic live", live: true, help: "Microphone is live. Click to mute it."))
        let muted = try XCTUnwrap(shellMicChip(.muted))
        XCTAssertEqual(muted, MicChipState(text: "Mic muted", live: false, help: "Microphone muted. Click to unmute it."))
    }

    func testTheStatusLineIsTheDashboardsUnlessThePageHasItsOwn() {
        let live = ConnectionSummary(id: "a", name: "Den", live: .connected, boundSlotId: nil)
        XCTAssertEqual(
            shellSubline(NavigationState(), connections: [live]),
            .status(headline: "Den", summary: "1 of 1 online", accent: DishTheme.success)
        )
        XCTAssertEqual(
            shellSubline(NavigationState(), connections: []),
            .status(
                headline: "No connections yet",
                summary: "Plug in a controller and pair a Satellite to get started",
                accent: DishTheme.muted
            )
        )
        XCTAssertEqual(
            shellSubline(NavigationState(destination: .settings, path: [.support]), connections: []),
            .note("Dish is free and open source. Donations keep it that way.")
        )
        XCTAssertEqual(
            shellSubline(NavigationState(destination: .settings, path: [.licenses]), connections: []),
            .note("Acknowledgements for the libraries Dish is built on.")
        )
        if case .note = shellSubline(NavigationState(destination: .settings, path: [.diagnostics]), connections: []) {
            XCTFail("Diagnostics carries the dashboard's line")
        }
        let pcDetail = NavigationState(destination: .connections, path: [.pcDetail(connectionId: "moonlight:10.0.0.5")])
        if case .note = shellSubline(pcDetail, connections: []) {
            XCTFail("PC detail carries the dashboard's line")
        }
    }

    func testToolbarSubtitleCollapsedTooltipsAndDockMenuState() {
        let live = ConnectionSummary(id: "a", name: "Den", live: .connected, boundSlotId: "p1", boundSlotIds: ["p1"])
        let state = shellState(NavigationState(), inputs(wake: WakeState(streamingSlotCount: 1), connections: [live]))
        XCTAssertEqual(state.subtitle, "Den · 1 of 1 online")
        XCTAssertEqual(state.top.map(\.collapsedHelp), ["Home (⌘1)", "Controllers (⌘2)", "Connections (⌘3)"])
        XCTAssertEqual(state.footer.map(\.collapsedHelp), ["Settings (⌘4)"])
        XCTAssertEqual(state.setUpCollapsedHelp, "Set up (⌘N)")
        XCTAssertEqual(state.pill?.help, L10n.app.liveSessionsTooltip)

        let unstable = ConnectionSummary(id: "b", name: "Loft", live: .unstable, boundSlotId: "p2", boundSlotIds: ["p2"])
        let dock = dockMenuState(connections: [live, unstable], slots: [], mic: .live, isScanning: false, canScan: true)
        XCTAssertEqual(dock.troubledReconnects.map(\.title), ["Reconnect Loft"])
        XCTAssertEqual(dock.stopStreamingTitle, "Stop streaming")
        XCTAssertEqual(dock.micToggleTitle, "Mute Microphone")
        XCTAssertTrue(dock.scanEnabled)

        let gatedDock = dockMenuState(connections: [], slots: [], mic: .hidden, isScanning: false, canScan: false)
        XCTAssertFalse(gatedDock.scanEnabled)
        let gatedMenuBar = menuBarState(connections: [], slots: [], mic: .hidden, isScanning: false, canScan: false)
        XCTAssertFalse(gatedMenuBar.scanEnabled)
    }

    func testRestoredRootDestinationClampsToRootPlaces() {
        XCTAssertEqual(restoredRootDestination(storedRawValue: "connections", state: NavigationState()), .connections)
        XCTAssertNil(restoredRootDestination(storedRawValue: "home", state: NavigationState()))
        XCTAssertNil(restoredRootDestination(storedRawValue: "invalid", state: NavigationState()))
        XCTAssertNil(restoredRootDestination(storedRawValue: "settings", state: NavigationState(path: [.diagnostics])))
        XCTAssertNil(restoredRootDestination(storedRawValue: "settings", state: NavigationState(showingWelcome: true)))
    }

    func testTheToolbarShowsOnlyManagedSessions() {
        let readyOne = ConnectionSummary(id: "a", name: "Den PC", live: .ready, boundSlotId: nil)
        let readyTwo = ConnectionSummary(id: "b", name: "Loft PC", live: .ready, boundSlotId: nil)
        let idleSingle = shellState(NavigationState(), inputs(connections: [readyOne]))
        XCTAssertNil(idleSingle.pill)

        let idleMany = shellState(NavigationState(), inputs(connections: [readyOne, readyTwo]))
        XCTAssertNil(idleMany.pill)

        let live = ConnectionSummary(id: "a", name: "Den PC", live: .connected, boundSlotId: "p1", boundSlotIds: ["p1"])
        let streaming = shellState(NavigationState(), inputs(wake: WakeState(streamingSlotCount: 1), connections: [live]))
        XCTAssertNotNil(streaming.pill)
    }

    func testRefusedFirstPadLeavesThePCReadyAndDisconnectable() {
        let idle = ConnectionSummary(id: "a", name: "Den", live: .connected, boundSlotId: nil, backendUnavailable: true)
        let state = shellState(NavigationState(), inputs(connections: [idle]))
        XCTAssertNil(state.pill)
        XCTAssertEqual(homePageState(HomeInputs(connections: [idle])).connections.map(\.id), [idle.id])
        let menu = menuBarState(connections: [idle], slots: [])
        XCTAssertEqual(menu.sessions.first?.disconnectTitle, L10n.app.disconnectMenu)
        XCTAssertEqual(dockMenuState(connections: [idle], slots: []).stopStreamingTitle, L10n.app.stopStreaming)
    }

    func testOnlyTheStreamingPCSuppliesTheHeaderAndLatency() throws {
        let idle = ConnectionSummary(id: "a", name: "Den", live: .connected, boundSlotId: nil, otherSlots: 2)
        let playing = ConnectionSummary(id: "b", name: "Loft", live: .connected, boundSlotId: "pad")
        let wake = WakeState(streamingSlotCount: 1)
        let pill = try XCTUnwrap(streamingPill(wake: wake, connections: [idle, playing]))
        XCTAssertEqual(pill.rows.map(\.id), [playing.id])
        let telemetry = [idle.id: HostLiveTelemetry(latencyMs: 8), playing.id: HostLiveTelemetry(latencyMs: 4)]
        let live = streamingPillWithTelemetry(pill, telemetry: telemetry)
        XCTAssertEqual(live.text, "Loft · Streaming · 1 pad · 4 ms")
    }

    func testIdleSatelliteLeavesTroubleAndMoonlightVisible() throws {
        let idle = ConnectionSummary(id: "a", name: "Den", live: .connected, boundSlotId: nil)
        let troubled = ConnectionSummary(id: "b", name: "Loft", live: .unstable, boundSlotId: nil)
        let host = ConnectionSummary(id: "c", name: "Office", live: .connected, boundSlotId: nil, kind: .moonlight)
        let pill = try XCTUnwrap(streamingPill(wake: WakeState(), connections: [idle, host, troubled]))
        XCTAssertEqual(pill.rows.map(\.id), [troubled.id, host.id])
        XCTAssertEqual(pill.text, L10n.app.nPcsStoppedResponding(2))
        XCTAssertEqual(pill.reconnectGroupLabel, L10n.app.reconnectNPcs(1))
    }

    func testValidConnectionIdsIncludesAlternateIdsForDualProtocolPcs() {
        let dual = ConnectionSummary(
            id: "mid:living-room",
            name: "Living Room",
            live: .ready,
            boundSlotId: nil,
            kind: .satellite,
            alternateIds: ["moonlight:192.0.2.50"]
        )
        let state = shellState(NavigationState(), inputs(connections: [dual]))
        XCTAssertEqual(Set(state.validConnectionIds), ["mid:living-room", "moonlight:192.0.2.50"])
    }
}
