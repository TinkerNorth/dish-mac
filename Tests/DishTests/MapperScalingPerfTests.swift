// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishEngine
import XCTest
@testable import Dish

/// Scaling and reactivity guardrails for card-grid mappers, search pre-filtering,
/// leaf telemetry injection, and populated-page loader gating at 100+ cards.
final class MapperScalingPerfTests: XCTestCase {

    private func makeFleet(pairedCount: Int, discoveredCount: Int, slotCount: Int) -> (
        paired: [ConnectionSummary],
        discovered: [ConnectionSummary],
        slots: [ControllerSlot]
    ) {
        let slots = (0 ..< slotCount).map { index in
            ControllerSlot(
                id: "pad-\(index)",
                name: "Controller \(index)",
                capabilities: ControllerCapabilities(hasMotion: true, hasTouchpad: true, hasLightbar: true),
                family: .dualSense
            )
        }
        let paired = (0 ..< pairedCount).map { index in
            let isMoonlight = index.isMultiple(of: 3)
            let live: LinkState = index.isMultiple(of: 2) ? .connected : .saved
            let bound = index < slotCount ? ["pad-\(index)"] : []
            return ConnectionSummary(
                id: isMoonlight ? "moonlight:10.0.1.\(index)" : "mid:pc-\(index)",
                name: "Rig \(index)",
                address: "10.0.1.\(index)",
                udpPort: isMoonlight ? nil : 9876,
                live: live,
                boundSlotId: bound.first,
                kind: isMoonlight ? .moonlight : .satellite,
                boundSlotIds: bound
            )
        }
        let discovered = (0 ..< discoveredCount).map { index in
            ConnectionSummary(
                id: "mid:found-\(index)",
                name: "Guest \(index)",
                address: "10.0.2.\(index)",
                udpPort: 9876,
                live: .found,
                boundSlotId: nil,
                boundSlotIds: []
            )
        }
        return (paired, discovered, slots)
    }

    func testHomeAndConnectionsScaleCleanlyAtOneHundredTwentyCards() {
        let fleet = makeFleet(pairedCount: 60, discoveredCount: 60, slotCount: 24)
        var facts = ConnectionsFacts()
        facts.localNetworkPrimed = true
        let boundSlots = fleet.slots.enumerated().map { index, slot -> ControllerSlot in
            var copy = slot
            if index < 12 {
                copy.boundConnectionId = fleet.paired[index].id
                copy.boundStatus = fleet.paired[index]
            }
            return copy
        }

        let home = homePageState(HomeInputs(
            slots: boundSlots,
            connections: fleet.paired
        ))
        XCTAssertEqual(home.bindings.count, 12)
        XCTAssertEqual(home.controllers.count, 12)
        XCTAssertEqual(home.connections.count, 60)

        let all = connectionsPageState(ConnectionsInputs(
            connections: fleet.paired,
            slots: boundSlots,
            facts: facts,
            openPairing: nil,
            discoveredConnections: fleet.discovered
        ))
        XCTAssertEqual(all.paired?.cards.count, 60)
        XCTAssertEqual(all.found?.cards.count, 60)
    }

    func testSearchPreFilterMatchesFilterPcCardsAcrossAllFields() {
        let fleet = makeFleet(pairedCount: 60, discoveredCount: 60, slotCount: 16)
        var facts = ConnectionsFacts()
        facts.localNetworkPrimed = true

        let unfiltered = connectionsPageState(ConnectionsInputs(
            connections: fleet.paired,
            slots: fleet.slots,
            facts: facts,
            openPairing: nil,
            discoveredConnections: fleet.discovered
        ))
        let allPairedCards = unfiltered.paired?.cards ?? []
        let allFoundCards = unfiltered.found?.cards ?? []

        for query in ["Rig 42", "10.0.2.17", "Moonlight", "Offline", "Streaming", "no-match-xyz"] {
            let filtered = connectionsPageState(ConnectionsInputs(
                connections: fleet.paired,
                slots: fleet.slots,
                facts: facts,
                openPairing: nil,
                discoveredConnections: fleet.discovered,
                searchQuery: query
            ))
            XCTAssertEqual(
                filtered.paired?.cards.map(\.id) ?? [],
                filterPcCards(allPairedCards, query: query).map(\.id),
                "paired search parity for query '\(query)'"
            )
            XCTAssertEqual(
                filtered.found?.cards.map(\.id) ?? [],
                filterPcCards(allFoundCards, query: query).map(\.id),
                "found search parity for query '\(query)'"
            )
        }
    }

    func testControllersPageSkipsDeadLegacyCardMappingByDefault() {
        let fleet = makeFleet(pairedCount: 4, discoveredCount: 0, slotCount: 20)
        let state = controllersPageState(
            slots: fleet.slots,
            surface: ControllerSurfaceFacts(),
            connections: fleet.paired
        )
        XCTAssertEqual(state.tiles.count, 20)
        guard case let .cards(legacy) = state.content else {
            return XCTFail("expected .cards content when slots are present")
        }
        XCTAssertTrue(legacy.isEmpty, "live ControllersPage must not double-map unused ControllerCardState")
    }

    func testPopulatedConnectionsDoesNotRunIdleDiscoveryLoaderWhenNotExplicitlyScanning() throws {
        let fleet = makeFleet(pairedCount: 2, discoveredCount: 0, slotCount: 0)
        var facts = ConnectionsFacts()
        facts.localNetworkPrimed = true
        facts.discoveryActive = true
        facts.scanning = false

        let populated = connectionsPageState(ConnectionsInputs(
            connections: fleet.paired,
            slots: [],
            facts: facts,
            openPairing: nil
        ))
        let found = try XCTUnwrap(populated.found)
        XCTAssertNotNil(found.emptyLine)
        XCTAssertNil(populated.searching, "passive background mDNS must not animate DishBar on populated ConnectionsPage")

        let zeroState = connectionsPageState(ConnectionsInputs(
            connections: [],
            slots: [],
            facts: facts,
            openPairing: nil
        ))
        XCTAssertNotNil(zeroState.zeroCanvas)
        XCTAssertEqual(zeroState.searching, "Looking for PCs on your network…")
    }

    func testLeafTelemetryInjectsLatencyAndRetryWithoutRebuildingPcCardModel() {
        let connected = ConnectionSummary(
            id: "mid:den",
            name: "Den",
            address: "10.0.0.5",
            udpPort: 9876,
            live: .connected,
            boundSlotId: "pad-0",
            boundSlotIds: ["pad-0"]
        )
        let card = homePcCardModel(connected, slotsById: ["pad-0": "DualSense"])
        let withoutTelemetry = pcCardLiveSessionValue(connectionId: connected.id, context: card.sessionLiveContext, telemetry: [:])
        let withRtt = pcCardLiveSessionValue(
            connectionId: connected.id,
            context: card.sessionLiveContext,
            telemetry: [connected.id: HostLiveTelemetry(latencyMs: 3.6, retryInSeconds: nil)]
        )
        XCTAssertEqual(withoutTelemetry, "Streaming")
        XCTAssertEqual(withRtt, "Streaming · 4 ms")

        let connecting = ConnectionSummary(
            id: "mid:den",
            name: "Den",
            address: "10.0.0.5",
            udpPort: 9876,
            live: .connecting,
            boundSlotId: nil,
            boundSlotIds: [],
            isRetrying: true
        )
        let connectingCard = homePcCardModel(connecting, slotsById: [:])
        XCTAssertEqual(connectingCard.visual.statusText, L10n.app.connectionLost, "P11 retrying card shows Connection lost")
        XCTAssertEqual(connectingCard.visual.action?.title, L10n.app.reconnectNow, "P11 retrying card offers Reconnect now")
        XCTAssertEqual(
            connectingCard.commandSpec,
            PcCardCommandSpec(primary: .reconnectNow, canDisconnect: true, canForget: true)
        )
        XCTAssertEqual(pcCardStatusText(connecting), L10n.app.connectionLost)

        let withRetry = pcCardLiveSessionValue(
            connectionId: connecting.id,
            context: connectingCard.sessionLiveContext,
            telemetry: [connecting.id: HostLiveTelemetry(latencyMs: nil, retryInSeconds: 5)]
        )
        XCTAssertEqual(withRetry, L10n.app.retryingInNSlotsHeld(5))
    }
}
