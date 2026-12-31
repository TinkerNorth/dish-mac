// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import XCTest
@testable import DishEngine

/// One row for one PC, whatever it answers to.
final class ConnectionSummaryMergerTests: XCTestCase {

    private func satellite(_ live: LinkState, _ record: PairingRecord) -> ConnectionSummary {
        ConnectionSummary(
            id: "mid:pc-1",
            name: "Den PC",
            address: "192.168.1.20",
            udpPort: 9876,
            live: live,
            boundSlotId: nil,
            availableProtocols: [.satellite],
            macAddress: "AA:BB:CC:DD:EE:FF",
            record: record
        )
    }

    private let apollo = ConnectionSummary(
        id: "moonlight:apollo-1",
        name: "Den PC",
        address: "192.168.1.20",
        live: .ready,
        boundSlotId: nil,
        kind: .moonlight,
        availableProtocols: [.moonlight],
        vendor: .apollo,
        macAddress: "AA:BB:CC:DD:EE:FF"
    )

    func testOnePcIsOneRowThatNamesEveryProtocol() {
        let merged = ConnectionSummaryMerger.deduplicateSummaries([satellite(.connected, .paired), apollo])
        XCTAssertEqual(merged.map(\.id), ["mid:pc-1"])
        XCTAssertEqual(merged.first?.availableProtocols, [.satellite, .moonlight])
    }

    func testARowOfThisMacsStaysBeforeOneOnlyAScanKnows() {
        let kept = { (row: ConnectionSummary) in ConnectionSummaryMerger.deduplicateSummaries([self.apollo, row]).map(\.id) }
        XCTAssertEqual(kept(satellite(.found, .unpaired)), ["mid:pc-1"], "both are this Mac's, and Satellite comes first")
        XCTAssertEqual(kept(satellite(.found, .none)), ["moonlight:apollo-1"])
    }
}
