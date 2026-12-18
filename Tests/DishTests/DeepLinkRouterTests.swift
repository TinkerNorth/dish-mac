// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import Foundation
import XCTest
@testable import Dish

/// Verifies `dish://` URL scheme routing (N-12) and the strict zero-auto-mutation
/// security invariant: deep links navigate, trigger read-only scans, or prefill
/// custom connections, never mutating pairings, bindings, or settings.
final class DeepLinkRouterTests: XCTestCase {

    private func route(_ string: String) -> DeepLinkAction? {
        guard let url = URL(string: string) else { return nil }
        return routeDeepLink(url)
    }

    func testRootDestinationsRouteCleanly() {
        XCTAssertEqual(route("dish://"), .navigate(.showDestination(.home)))
        XCTAssertEqual(route("dish://home"), .navigate(.showDestination(.home)))
        XCTAssertEqual(route("DISH://Home"), .navigate(.showDestination(.home)))
        XCTAssertEqual(route("dish://controllers"), .navigate(.showDestination(.controllers)))
        XCTAssertEqual(route("dish://connections"), .navigate(.showDestination(.connections)))
        XCTAssertEqual(route("dish://settings"), .navigate(.showDestination(.settings)))
    }

    func testDetailAndWorkflowPagesRouteCleanly() {
        XCTAssertEqual(route("dish://controllers/pad-1"), .navigate(.showPage(.controller(slotId: "pad-1"))))
        XCTAssertEqual(route("dish://controller/pad-1"), .navigate(.showPage(.controller(slotId: "pad-1"))))
        XCTAssertEqual(route("dish://connections/mid:den"), .navigate(.showPage(.pcDetail(connectionId: "mid:den"))))
        XCTAssertEqual(route("dish://pc/mid:den"), .navigate(.showPage(.pcDetail(connectionId: "mid:den"))))
        XCTAssertEqual(route("dish://diagnostics"), .navigate(.showPage(.diagnostics)))
        XCTAssertEqual(route("dish://setup"), .navigate(.showPage(.setup(seedSlotId: nil))))
        XCTAssertEqual(route("dish://setup?slot=pad-2"), .navigate(.showPage(.setup(seedSlotId: "pad-2"))))
        XCTAssertEqual(route("dish://scan"), .scan)
    }

    func testUnknownIdsCalmlyFallBackToParentListOrUnseededSetup() {
        let slots: Set = ["pad-1"]
        let pcs: Set = ["mid:den"]
        XCTAssertEqual(
            resolveDeepLinkRequest(.showPage(.controller(slotId: "pad-1")), knownSlotIds: slots, knownConnectionIds: pcs),
            .showPage(.controller(slotId: "pad-1"))
        )
        XCTAssertEqual(
            resolveDeepLinkRequest(.showPage(.controller(slotId: "missing")), knownSlotIds: slots, knownConnectionIds: pcs),
            .showDestination(.controllers)
        )
        XCTAssertEqual(
            resolveDeepLinkRequest(.showPage(.pcDetail(connectionId: "mid:den")), knownSlotIds: slots, knownConnectionIds: pcs),
            .showPage(.pcDetail(connectionId: "mid:den"))
        )
        XCTAssertEqual(
            resolveDeepLinkRequest(.showPage(.pcDetail(connectionId: "missing")), knownSlotIds: slots, knownConnectionIds: pcs),
            .showDestination(.connections)
        )
        XCTAssertEqual(
            resolveDeepLinkRequest(.showPage(.setup(seedSlotId: "missing")), knownSlotIds: slots, knownConnectionIds: pcs),
            .showPage(.setup(seedSlotId: nil))
        )
    }

    func testCustomConnectionPrefillsWithoutAutoMutating() {
        XCTAssertEqual(
            route("dish://custom-connection"),
            .customConnection(proto: .satellite, prefillAddress: "", prefillUdpPort: "")
        )
        XCTAssertEqual(
            route("dish://custom-connection?protocol=moonlight&address=10.0.0.9"),
            .customConnection(proto: .moonlight, prefillAddress: "10.0.0.9", prefillUdpPort: "")
        )
        XCTAssertEqual(
            route("dish://custom-connection?protocol=satellite&address=192.168.1.50:9443&port=9876"),
            .customConnection(proto: .satellite, prefillAddress: "192.168.1.50:9443", prefillUdpPort: "9876")
        )
    }

    func testMalformedUnknownAndMutatingUrlsAreRejected() {
        XCTAssertNil(route("https://dish.tinkernorth.com/home"))
        XCTAssertNil(route("dish://controller/"))
        XCTAssertNil(route("dish://controllers/pad-1/extra"))
        XCTAssertNil(route("dish://connections/mid:den/extra"))
        XCTAssertNil(route("dish://pc/"))
        XCTAssertNil(route("dish://home/extra"))
        XCTAssertNil(route("dish://forget/mid:den"))
        XCTAssertNil(route("dish://unbind/pad-1"))
        XCTAssertNil(route("dish://pair/10.0.0.5"))
        XCTAssertNil(route("dish://unknown"))
    }
}
