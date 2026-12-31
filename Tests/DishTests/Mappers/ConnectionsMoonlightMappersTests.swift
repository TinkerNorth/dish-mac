// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishEngine
import XCTest
@testable import Dish

/// Unified Connections page coverage for Moonlight hosts across pairing,
/// connecting, streaming, stale/re-pair, and Forget confirmation states.
final class ConnectionsMoonlightMappersTests: XCTestCase {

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

    private func facts(pairing: Set<String> = [], pendingForget: String? = nil) -> ConnectionsFacts {
        var value = ConnectionsFacts()
        value.localNetworkPrimed = true
        value.moonlight.pairingInFlight = pairing
        value.pendingForget = pendingForget
        return value
    }

    func testMoonlightHostCardsCoverPairingInFlightConnectingConnectedStaleAndForget() throws {
        let staleHost = host(live: .stale)
        let pairingState = connectionsPageState(
            ConnectionsInputs(connections: [staleHost], slots: [], facts: facts(pairing: [staleHost.id]), openPairing: nil)
        )
        let pairingCard = try XCTUnwrap(pairingState.paired?.cards.first)
        XCTAssertEqual(pairingCard.visual.statusText, "Pairing…")
        XCTAssertEqual(pairingCard.visual.action?.title, "Cancel")
        XCTAssertEqual(pairingCard.commandSpec.primary, .cancel)

        let connectingState = connectionsPageState(
            ConnectionsInputs(connections: [host(live: .connecting)], slots: [], facts: facts(), openPairing: nil)
        )
        let connectingCard = try XCTUnwrap(connectingState.paired?.cards.first)
        XCTAssertEqual(connectingCard.visual.statusText, "Connecting…")
        XCTAssertEqual(connectingCard.visual.action?.title, "Cancel")
        XCTAssertEqual(connectingCard.commandSpec.primary, .cancel)

        let connectedState = connectionsPageState(
            ConnectionsInputs(connections: [host(live: .connected, bound: ["pad-1"])], slots: [], facts: facts(), openPairing: nil)
        )
        let connectedCard = try XCTUnwrap(connectedState.paired?.cards.first)
        XCTAssertEqual(connectedCard.visual.statusText, "Streaming")
        XCTAssertTrue(connectedCard.commandSpec.canDisconnect)
        XCTAssertTrue(connectedCard.commandSpec.canForget)

        let staleState = connectionsPageState(
            ConnectionsInputs(connections: [staleHost], slots: [], facts: facts(), openPairing: nil)
        )
        let staleCard = try XCTUnwrap(staleState.paired?.cards.first)
        XCTAssertEqual(staleCard.visual.action?.title, "Pair again")
        XCTAssertEqual(staleCard.commandSpec.primary, .pairAgain)

        let forgetState = connectionsPageState(
            ConnectionsInputs(connections: [staleHost], slots: [], facts: facts(pendingForget: staleHost.id), openPairing: nil)
        )
        XCTAssertTrue(forgetState.forget.shown)
        XCTAssertEqual(forgetState.forget.title, "Forget Apollo?")
        XCTAssertTrue(forgetState.forget.message.contains("Apollo keeps its own record"))
    }
}
