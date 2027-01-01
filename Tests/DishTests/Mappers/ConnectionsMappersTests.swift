// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishEngine
import XCTest
@testable import Dish

/// The Connections page as data (`D-84.4` unified Satellite + Moonlight):
/// page tools outside cards, semantic Local Network blockers, unboxed zero-state
/// discovery canvas, unified `Paired` and `Found on network` `HomePcCard` grids,
/// enabled `Cancel` on `.connecting` rows, shared scan/found helpers, and Forget.
final class ConnectionsMappersTests: XCTestCase {

    private let desk = DiscoveredServer(name: "Desk", ip: "10.0.0.5", machineId: "desk", source: .mdns)

    private func satellite(
        _ live: LinkState,
        name: String = "Den",
        bound: [String] = [],
        compat: ProtocolCompat = .unknown
    ) -> ConnectionSummary {
        ConnectionSummary(
            id: "mid:den",
            name: name,
            address: "10.0.0.2",
            udpPort: 9876,
            live: live,
            boundSlotId: bound.first,
            compat: compat,
            boundSlotIds: bound
        )
    }

    /// A PC of this Mac's list that it holds no key for.
    private func keyless(_ live: LinkState) -> ConnectionSummary {
        var den = satellite(live)
        den.record = .unpaired
        return den
    }

    private func host(live: LinkState = .ready, bound: [String] = []) -> ConnectionSummary {
        ConnectionSummary(
            id: "moonlight:10.0.0.9",
            name: "Apollo",
            address: "10.0.0.9",
            live: live,
            boundSlotId: bound.first,
            kind: .moonlight,
            boundSlotIds: bound
        )
    }

    private func inputs(
        _ connections: [ConnectionSummary] = [],
        slots: [ControllerSlot] = [],
        facts: ConnectionsFacts = ConnectionsFacts(),
        open: OpenPairing? = nil,
        discovered: [ConnectionSummary] = [],
        moonlightPin: MoonlightPinPrompt? = nil
    ) -> ConnectionsInputs {
        ConnectionsInputs(
            connections: connections,
            slots: slots,
            facts: facts,
            openPairing: open,
            discoveredConnections: discovered,
            moonlightPin: moonlightPin
        )
    }

    private func facts(
        discovered: [DiscoveredServer] = [],
        moonlightDiscovered: [MoonlightHost] = [],
        scanning: Bool = false,
        discoveryActive: Bool = false,
        denied: Bool = false,
        pairing: Set<String> = [],
        primed: Bool = true
    ) -> ConnectionsFacts {
        var facts = ConnectionsFacts()
        facts.localNetworkPrimed = primed
        facts.discovered = discovered
        facts.moonlight.discovered = moonlightDiscovered
        facts.scanning = scanning
        facts.discoveryActive = discoveryActive
        facts.localNetworkDenied = denied
        facts.pairingInFlight = pairing
        return facts
    }

    // MARK: - A connection's words

    func testATitleIsTheNameElseTheAddress() {
        XCTAssertEqual(connectionTitle(satellite(.saved)), "Den")
        XCTAssertEqual(connectionTitle(satellite(.saved, name: "")), "10.0.0.2")
    }

    func testTheAddressLineIsIpAndUdpPortForASatelliteAndTheProtocolForAHost() {
        XCTAssertEqual(connectionAddressLine(satellite(.saved)), "10.0.0.2 • UDP 9876")
        XCTAssertEqual(connectionAddressLine(host()), "10.0.0.9 • Moonlight")
        let portless = ConnectionSummary(id: "x", name: "", address: "10.0.0.3", live: .saved, boundSlotId: nil)
        XCTAssertEqual(connectionAddressLine(portless), "10.0.0.3")
    }

    func testLatencyShowsOnlyWhileASessionIsUpWithAnAck() {
        XCTAssertEqual(latencyText(satellite(.connected), latencyMs: 3.25), "3.2 ms")
        XCTAssertEqual(latencyText(satellite(.unstable), latencyMs: 8), "8.0 ms")
        XCTAssertNil(latencyText(satellite(.connected)), "no ack yet")
        XCTAssertNil(latencyText(satellite(.saved), latencyMs: 3), "a resting link has no latency")
    }

    // MARK: - Chips (used by Moonlight hosts & Setup found rows)

    func testTheLinkChipSpeaksTheDesktopsWordsAndTones() {
        let chips = [LinkState.found, .stale, .saved, .ready, .connecting, .connected, .unstable].map { linkChip($0) }
        XCTAssertEqual(chips.map(\.text), ["Found", "Needs pairing", "Offline", "Ready", "Connecting…", "Online", "Unsteady"])
        XCTAssertEqual(
            chips.map(\.color),
            [
                DishTheme.muted,
                DishTheme.warning,
                DishTheme.muted,
                DishTheme.primary,
                DishTheme.warning,
                DishTheme.success,
                DishTheme.warning
            ]
        )
    }

    func testTheTierChipCarriesItsHelpAndTheCompatChipOnlyWhenItSaysSomething() {
        XCTAssertEqual(tierChip(.satellite).text, linkTierText(.satellite))
        XCTAssertEqual(tierChip(.moonlight).help, linkTierHelp(.moonlight))
        XCTAssertNil(compatChip(.current))
        XCTAssertNil(compatChip(.unknown))
        XCTAssertEqual(compatChip(.dishUpdateRequired), ChipState(text: "Dish update required", color: DishTheme.error))
    }

    // MARK: - Shared scan, priming, found rows, and Satellite actions

    func testTheScanButtonReportsTheSweepAndTheBarRunsWithHostsPresent() {
        XCTAssertEqual(
            scanControl(scanning: false),
            ScanControlState(title: "Scan again", enabled: true, statusLabel: nil)
        )
        XCTAssertEqual(
            scanControl(scanning: true, hasAnyPcs: false),
            ScanControlState(title: "Scan again", enabled: false, statusLabel: nil)
        )
        XCTAssertEqual(
            scanControl(scanning: false, discoveryActive: true, hasAnyPcs: true),
            ScanControlState(title: "Scan again", enabled: true, statusLabel: "Searching…")
        )
    }

    func testAFoundRowNamesTheServerHowItWasHeardAndOffersPair() {
        let state = foundRow(desk, inputs(facts: facts(discovered: [desk])))
        XCTAssertEqual(state, FoundRowState(
            id: desk.id,
            title: "Desk",
            detail: "10.0.0.5 · mDNS",
            chips: [tierChip(.satellite), linkChip(.found)],
            pairTitle: "Pair",
            pairEnabled: true,
            pairing: nil
        ))
    }

    func testAFoundRowPairingReadsPairingAndOpensItsCard() {
        let open = OpenPairing(server: desk, attempt: PairingAttempt(clientPin: "1234", phase: .awaiting))
        let row = foundRow(desk, inputs(facts: facts(discovered: [desk], pairing: [desk.id]), open: open))
        XCTAssertEqual(row.pairTitle, "Pairing…")
        XCTAssertFalse(row.pairEnabled)
        XCTAssertEqual(row.pairing, open)
    }

    func testSatelliteActionsExposeEnabledCancelWhileConnecting() {
        let action = { (live: LinkState, pairing: Bool) in satelliteActions(self.satellite(live), pairing: pairing) }
        let disconnect = SatelliteActionState(kind: .disconnect, title: "Disconnect", enabled: true, working: false)
        XCTAssertEqual(action(.connected, false), [disconnect])
        XCTAssertEqual(action(.unstable, false), [disconnect])
        XCTAssertEqual(
            action(.connecting, false),
            [SatelliteActionState(kind: .cancel, title: "Cancel", enabled: true, working: false)],
            "D-84.1: .connecting exposes enabled Cancel"
        )
        for unpaired in [LinkState.found, .stale] {
            XCTAssertEqual(action(unpaired, false), [SatelliteActionState(kind: .pair, title: "Pair", enabled: true, working: false)])
            XCTAssertEqual(action(unpaired, true), [SatelliteActionState(kind: .pair, title: "Pairing…", enabled: false, working: true)])
        }
        let connect = SatelliteActionState(kind: .connect, title: "Connect", enabled: true, working: false)
        XCTAssertEqual(action(.saved, false), [connect])
        XCTAssertEqual(action(.ready, false), [connect])
    }
}

// MARK: - D-84.4 Unified Connections page

extension ConnectionsMappersTests {

    func testScanningWithOnlyPairedPCsDoesNotAppendAnEmptyFoundSection() {
        let state = connectionsPageState(inputs([satellite(.ready)], facts: facts(scanning: true)))
        XCTAssertNotNil(state.paired)
        XCTAssertEqual(state.searching, "Searching…")
        XCTAssertNil(state.found, "The page owns progress above the paired grid")
    }

    func testMoonlightScanStaysVisibleWhenFilteringHidesEveryCard() {
        var active = facts()
        active.moonlight.scanning = true
        var query = inputs([host()], facts: active)
        query.searchQuery = "not present"
        let state = connectionsPageState(query)
        XCTAssertNotNil(state.searchEmpty)
        XCTAssertNil(state.zeroCanvas)
        XCTAssertNil(state.found)
        XCTAssertEqual(state.searching, "Searching…")
        XCTAssertFalse(state.scan.enabled)
    }

    func testAnInFlightScanCannotOutliveItsPermissionInThePageBar() {
        for blocked in [facts(scanning: true, primed: false), facts(scanning: true, denied: true)] {
            let state = connectionsPageState(inputs(facts: blocked))
            XCTAssertNil(state.searching)
            XCTAssertEqual(state.scan, ConnectionsScanAction(title: "Scan again", enabled: false))
        }
    }

    func testEmptyPermittedConnectionsShowsUnboxedZeroCanvasWithTopPageBarOnly() {
        let scanningState = connectionsPageState(inputs(facts: facts(discoveryActive: true)))
        XCTAssertEqual(scanningState.customConnectionTitle, "Custom connection")
        XCTAssertEqual(scanningState.scan, ConnectionsScanAction(title: "Scan again", enabled: true))
        XCTAssertNil(scanningState.paired, "Nothing paired yet card is retired")
        XCTAssertNil(scanningState.found)
        XCTAssertNil(scanningState.blocker)
        XCTAssertEqual(scanningState.searching, "Looking for PCs on your network…")
        XCTAssertEqual(scanningState.zeroCanvas, ConnectionsZeroCanvasState(
            title: nil,
            message: "Scanning your network over mDNS and UDP broadcast. PCs appear here as they answer.",
            getApp: "Get Satellite",
            getAppURL: URL(string: DishLinks.satellite)
        ))

        let idleState = connectionsPageState(inputs(facts: facts(scanning: false, discoveryActive: false)))
        XCTAssertNil(idleState.searching)
        XCTAssertEqual(idleState.zeroCanvas, ConnectionsZeroCanvasState(
            title: "No PCs found yet",
            message: "A PC shows up here once the free Satellite app is running on it and both machines are on the same network.",
            getApp: "Get Satellite",
            getAppURL: URL(string: DishLinks.satellite)
        ))
    }

    func testUnprimedAndDeniedBlockersShowSemanticBlockerWhileKeepingPairedPcsVisible() {
        let pairedSat = satellite(.ready)
        let unprimed = connectionsPageState(inputs([pairedSat], facts: facts(primed: false)))
        XCTAssertFalse(unprimed.scan.enabled)
        XCTAssertEqual(unprimed.paired?.cards.map(\.id), [pairedSat.id])
        XCTAssertNil(unprimed.found)
        XCTAssertNil(unprimed.zeroCanvas)
        XCTAssertEqual(unprimed.blocker, .priming(
            title: L10n.app.macosWillAskForTheNetwork,
            message: L10n.app.allowLocalNetworkToScan,
            action: "Continue",
            tone: DishTheme.primary
        ))

        let denied = connectionsPageState(inputs([pairedSat], facts: facts(denied: true)))
        XCTAssertFalse(denied.scan.enabled)
        XCTAssertEqual(denied.paired?.cards.map(\.id), [pairedSat.id])
        XCTAssertNil(denied.found)
        XCTAssertNil(denied.zeroCanvas)
        XCTAssertEqual(denied.blocker, .denied(
            title: "Local Network access is off",
            message: L10n.app.localNetworkDenied,
            settings: SettingsLinkState(
                title: "Open System Settings",
                url: URL(string: DishLinks.localNetworkSettings)
            ),
            tone: DishTheme.warning
        ))
    }

    func testConnectionsUnifiesSatelliteAndMoonlightUnderPairedAndFoundOnNetwork() throws {
        let pairedSat = satellite(.connecting)
        let pairedMoon = host(live: .ready)
        let moonDisc = MoonlightHost(name: "Living Room", address: "10.0.0.15", uniqueId: "moon-found")
        let discoveredSat = ConnectionSummary(
            id: desk.id,
            name: "Desk",
            address: desk.ip,
            live: .found,
            boundSlotId: nil
        )
        let discoveredMoon = ConnectionSummary(
            id: moonDisc.id,
            name: "Living Room",
            address: moonDisc.address,
            live: .found,
            boundSlotId: nil,
            kind: .moonlight
        )
        let activeFacts = facts(scanning: true, discoveryActive: true)
        let state = connectionsPageState(inputs(
            [pairedSat, pairedMoon],
            facts: activeFacts,
            discovered: [discoveredSat, discoveredMoon]
        ))

        XCTAssertEqual(state.scan, ConnectionsScanAction(title: "Scan again", enabled: false))
        XCTAssertEqual(state.searching, "Searching…")
        XCTAssertNil(state.blocker)
        XCTAssertNil(state.zeroCanvas)

        let paired = try XCTUnwrap(state.paired)
        XCTAssertEqual(paired.title, "Paired")
        XCTAssertEqual(paired.cards.map(\.id), [pairedSat.id, pairedMoon.id])
        XCTAssertEqual(paired.cards[0].visual.action?.title, "Cancel", ".connecting Satellite card renders enabled Cancel")
        XCTAssertEqual(paired.cards[0].commandSpec.primary, .cancel)
        XCTAssertEqual(paired.cards[1].visual.kindLabel, "Moonlight host")
        XCTAssertEqual(paired.cards[1].visual.action?.title, "Connect")

        let found = try XCTUnwrap(state.found)
        XCTAssertEqual(found.title, "Found on network")
        XCTAssertNil(found.emptyLine)
        XCTAssertEqual(found.cards.map(\.id), [discoveredSat.id, discoveredMoon.id])
        XCTAssertEqual(found.cards[0].commandSpec.primary, .pair)
        XCTAssertEqual(found.cards[1].commandSpec.primary, .pair)
    }

    /// Pairing, cancelling it and every reconnect change a card's chip, and none of them may move the card.
    func testACardsSectionFollowsWhatThisMacHoldsAndNeverTheChip() {
        for live in [LinkState.found, .stale, .saved, .ready, .connecting, .connected, .unstable] {
            for (record, section) in [(PairingRecord.unpaired, "Found"), (.refused, "Paired"), (.paired, "Paired")] {
                var den = satellite(live)
                den.record = record
                let state = connectionsPageState(inputs([den], facts: facts(pairing: [den.id])))
                XCTAssertEqual(state.found?.cards.map(\.id) ?? [], section == "Found" ? [den.id] : [], "\(live), \(record)")
                XCTAssertEqual(state.paired?.cards.map(\.id) ?? [], section == "Paired" ? [den.id] : [], "\(live), \(record)")
            }
        }
    }

    func testAPcWithoutAKeyStandsAfterWhatOnlyAScanKnowsWhetherOrNotItIsThere() throws {
        let stranger = MoonlightHost(name: "Zed", address: "10.0.0.15", uniqueId: "moon-found")
        for (live, text) in [(LinkState.found, "Found"), (.saved, "Offline")] {
            let scan = facts(discovered: [desk], moonlightDiscovered: [stranger])
            let state = connectionsPageState(inputs([keyless(live), host()], facts: scan))
            XCTAssertEqual(state.paired?.cards.map(\.id), [host().id])
            let found = try XCTUnwrap(state.found?.cards)
            XCTAssertEqual(found.map(\.name), ["Desk", "Zed", "Den"])
            XCTAssertEqual(found.last?.visual.statusText, text)
            XCTAssertEqual(found.map(\.commandSpec.canForget), [false, false, true], "a scan's own finds are nothing to forget")
        }
    }

    func testAPcWithoutAKeyIsSeenToWakeWhereItStands() {
        var waking = inputs([keyless(.saved)], facts: facts())
        waking.wakingConnectionIds = [keyless(.saved).id]
        XCTAssertEqual(connectionsPageState(waking).found?.cards.map(\.visual.statusText), ["Waking…"])
    }

    func testAPcWithoutAKeyIsNoSignThatTheNetworkIsOpen() {
        let denied = connectionsPageState(inputs([keyless(.saved)], facts: facts(denied: true)))
        XCTAssertEqual(denied.found?.cards.map(\.id), [keyless(.saved).id])
        XCTAssertEqual(denied.blocker?.tone, DishTheme.warning, "macOS keeps Dish off the network")
    }

    func testPopulatedPairedWithIdleEmptyFoundShowsCalmMutedLineInsteadOfBox() throws {
        let pairedMoon = host(live: .ready)
        let state = connectionsPageState(inputs([pairedMoon], facts: facts(scanning: false, discoveryActive: false)))
        XCTAssertNotNil(state.paired)
        let found = try XCTUnwrap(state.found)
        XCTAssertNil(state.searching)
        XCTAssertTrue(found.cards.isEmpty)
        XCTAssertEqual(found.emptyLine, ConnectionsEmptyFoundLineState(
            text: "No new PCs found",
            getApp: "Get Satellite",
            getAppURL: URL(string: DishLinks.satellite)
        ))
    }

    func testInlinePairingAndMoonlightPinAttachToMatchingSectionOrOrphanFallback() {
        let discoveredSat = ConnectionSummary(id: desk.id, name: "Desk", address: desk.ip, live: .found, boundSlotId: nil)
        let open = OpenPairing(server: desk, attempt: PairingAttempt(clientPin: "1234", phase: .awaiting))
        let moonDisc = MoonlightHost(name: "Apollo", address: "10.0.0.9")
        let pin = MoonlightPinPrompt(host: moonDisc, pin: "0451")

        let satFoundState = connectionsPageState(
            inputs(facts: facts(), open: open, discovered: [discoveredSat], moonlightPin: pin)
        )
        XCTAssertEqual(satFoundState.found?.openPairing, open)
        XCTAssertEqual(satFoundState.orphanMoonlightPin?.hostId, moonDisc.id)

        let moonPaired = ConnectionSummary(
            id: moonDisc.id,
            name: "Apollo",
            address: moonDisc.address,
            live: .stale,
            boundSlotId: nil,
            kind: .moonlight
        )
        let pairedPinState = connectionsPageState(inputs([moonPaired], facts: facts(), moonlightPin: pin))
        XCTAssertEqual(pairedPinState.paired?.moonlightPin?.hostId, moonDisc.id)
        XCTAssertNil(pairedPinState.orphanMoonlightPin)
    }

    func testSearchQueryFiltersPairedAndFoundPcsAndShowsCalmEmptyState() {
        let pairedSat = satellite(.connected, name: "Den")
        let pairedMoon = host(live: .ready)
        let discoveredSat = ConnectionSummary(id: desk.id, name: "Desk", address: desk.ip, live: .found, boundSlotId: nil)
        var queryInputs = inputs([pairedSat, pairedMoon], facts: facts(), discovered: [discoveredSat])
        queryInputs.searchQuery = "10.0.0.5"
        let matched = connectionsPageState(queryInputs)
        XCTAssertNil(matched.paired)
        XCTAssertEqual(matched.found?.cards.map(\.id), [discoveredSat.id])
        XCTAssertNil(matched.searchEmpty)

        queryInputs.searchQuery = "nonexistent-host"
        let empty = connectionsPageState(queryInputs)
        XCTAssertNil(empty.paired)
        XCTAssertNil(empty.found)
        XCTAssertNil(empty.zeroCanvas)
        XCTAssertEqual(empty.searchEmpty?.title, L10n.app.noMatchingPcsTitle)
    }
}
