// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Combine
import DishCore
import DishEngine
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
        XCTAssertEqual(route("dish://binding/pad-1"), .navigate(.showPage(.editBinding(slotId: "pad-1", preselectedConnectionId: nil))))
        XCTAssertEqual(route("dish://bindings/pad-1"), .navigate(.showPage(.editBinding(slotId: "pad-1", preselectedConnectionId: nil))))
        XCTAssertEqual(route("dish://bindings"), .navigate(.showDestination(.home)))
        XCTAssertEqual(route("dish://controllers/pad-1"), .navigate(.showPage(.controller(slotId: "pad-1"))))
        XCTAssertEqual(route("dish://controller/pad-1"), .navigate(.showPage(.controller(slotId: "pad-1"))))
        XCTAssertEqual(route("dish://connections/mid:den"), .navigate(.showPage(.pcDetail(connectionId: "mid:den"))))
        XCTAssertEqual(route("dish://pc/mid:den"), .navigate(.showPage(.pcDetail(connectionId: "mid:den"))))
        XCTAssertEqual(route("dish://diagnostics"), .navigate(.showPage(.diagnostics)))
        XCTAssertEqual(route("dish://setup"), .navigate(.showPage(.setup(seedSlotId: nil))))
        XCTAssertEqual(route("dish://setup?slot=pad-2"), .navigate(.showPage(.setup(seedSlotId: "pad-2"))))
        XCTAssertEqual(route("dish://scan"), .scan)
    }

    func testUnknownIdsCalmlyFallBackToParentListOrUnseededSetupWithNotice() {
        let slots: Set = ["pad-1"]
        let pcs: Set = ["mid:den"]
        XCTAssertEqual(
            resolveDeepLinkRequest(.showPage(.controller(slotId: "pad-1")), knownSlotIds: slots, knownConnectionIds: pcs),
            ResolvedDeepLink(request: .showPage(.controller(slotId: "pad-1")), notice: nil)
        )
        XCTAssertEqual(
            resolveDeepLinkRequest(.showPage(.controller(slotId: "missing")), knownSlotIds: slots, knownConnectionIds: pcs),
            ResolvedDeepLink(request: .showDestination(.controllers), notice: .controllerNotFound)
        )
        XCTAssertEqual(
            resolveDeepLinkRequest(
                .showPage(.editBinding(slotId: "pad-1", preselectedConnectionId: nil)),
                knownSlotIds: slots,
                knownConnectionIds: pcs
            ),
            ResolvedDeepLink(request: .showPage(.editBinding(slotId: "pad-1", preselectedConnectionId: nil)), notice: nil)
        )
        XCTAssertEqual(
            resolveDeepLinkRequest(
                .showPage(.editBinding(slotId: "missing", preselectedConnectionId: nil)),
                knownSlotIds: slots,
                knownConnectionIds: pcs
            ),
            ResolvedDeepLink(request: .showDestination(.home), notice: .controllerNotFound)
        )
        XCTAssertEqual(
            resolveDeepLinkRequest(.showPage(.pcDetail(connectionId: "mid:den")), knownSlotIds: slots, knownConnectionIds: pcs),
            ResolvedDeepLink(request: .showPage(.pcDetail(connectionId: "mid:den")), notice: nil)
        )
        XCTAssertEqual(
            resolveDeepLinkRequest(.showPage(.pcDetail(connectionId: "missing")), knownSlotIds: slots, knownConnectionIds: pcs),
            ResolvedDeepLink(request: .showDestination(.connections), notice: .pcNotFound)
        )
        XCTAssertEqual(
            resolveDeepLinkRequest(.showPage(.setup(seedSlotId: "missing")), knownSlotIds: slots, knownConnectionIds: pcs),
            ResolvedDeepLink(request: .showPage(.setup(seedSlotId: nil)), notice: .controllerNotFound)
        )
        XCTAssertEqual(
            resolveDeepLinkRequest(.showDestination(.settings), knownSlotIds: slots, knownConnectionIds: pcs),
            ResolvedDeepLink(request: .showDestination(.settings), notice: nil)
        )
    }

    func testCustomConnectionPrefillsHostAndAddressAliasesWithoutAutoMutating() {
        XCTAssertEqual(
            route("dish://custom-connection"),
            .customConnection(proto: .satellite, prefillAddress: "", prefillUdpPort: "")
        )
        XCTAssertEqual(
            route("dish://custom-connection?host=10.0.0.12&protocol=moonlight"),
            .customConnection(proto: .moonlight, prefillAddress: "10.0.0.12", prefillUdpPort: "")
        )
        XCTAssertEqual(
            route("dish://custom-connection?host=192.168.1.40:9443&protocol=satellite&port=9876"),
            .customConnection(proto: .satellite, prefillAddress: "192.168.1.40:9443", prefillUdpPort: "9876")
        )
        XCTAssertEqual(
            route("dish://custom-connection?protocol=moonlight&address=10.0.0.9"),
            .customConnection(proto: .moonlight, prefillAddress: "10.0.0.9", prefillUdpPort: "")
        )
        XCTAssertEqual(
            route("dish://custom-connection?host=primary.local&address=fallback.local"),
            .customConnection(proto: .satellite, prefillAddress: "primary.local", prefillUdpPort: "")
        )
    }

    @MainActor
    func testColdLaunchSlotHydrationWaitsForArrivalAndTimesOutCleanly() async {
        let subject = PassthroughSubject<[ControllerSlot], Never>()
        var slots: [ControllerSlot] = []
        let arrivingPad = ControllerSlot(id: "pad-cold", name: "DualSense")

        let emitter = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 25_000_000)
            slots = [arrivingPad]
            subject.send(slots)
        }
        await awaitSlotHydrationIfNeeded(
            targetSlotId: "pad-cold",
            currentSlots: { slots },
            slotsPublisher: subject.eraseToAnyPublisher(),
            timeoutNanoseconds: 300_000_000
        )
        await emitter.value
        XCTAssertEqual(slots.map(\.id), ["pad-cold"], "cold-launch deep link waits for initial slot hydration")

        // When no slots arrive, timeout resolves promptly without hanging.
        let emptySubject = PassthroughSubject<[ControllerSlot], Never>()
        await awaitSlotHydrationIfNeeded(
            targetSlotId: "missing",
            currentSlots: { [] },
            slotsPublisher: emptySubject.eraseToAnyPublisher(),
            timeoutNanoseconds: 30_000_000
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
