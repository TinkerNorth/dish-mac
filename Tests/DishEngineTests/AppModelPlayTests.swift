// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Combine
import DishCore
import Foundation
import XCTest
@testable import DishEngine

@MainActor
final class AppModelPlayTests: XCTestCase {

    private var defaults: UserDefaults!
    private var suiteName: String!
    private var cancellables: Set<AnyCancellable> = []

    override func setUp() async throws {
        try await super.setUp()
        suiteName = "com.tinkernorth.dish.tests.AppModelPlayTests.\(UUID().uuidString)"
        defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
    }

    override func tearDown() async throws {
        cancellables.removeAll()
        if let suiteName {
            UserDefaults.standard.removePersistentDomain(forName: suiteName)
        }
        defaults = nil
        suiteName = nil
        try await super.tearDown()
    }

    private func makeModel(server: DiscoveredServer) -> AppModel {
        let store = ConnectionStore(defaults: defaults, keyStore: InMemoryKeyStore())
        store.remember(server)
        store.markScreenGranted(for: server.id)
        let moonlight = MoonlightConnectionManager(
            store: MoonlightHostStore(defaults: defaults),
            gateway: ScriptedMoonlightGateway(),
            identity: nil,
            edges: FakeMoonlightEdges(),
            discover: { [] }
        )
        return AppModel(
            store: store,
            defaults: defaults,
            moonlight: moonlight,
            discovery: WifiConnectionManager.DiscoveryPaths(scan: {
                WifiConnectionManager.ScanResult(broadcast: [], mdns: [])
            })
        )
    }

    func testAutoBindEmitsUndoNoticeOnlyWhenCardStaysInViewAndUndoRestores() {
        let server = DiscoveredServer(name: "Den", ip: "192.0.2.10", machineId: "den")
        let model = makeModel(server: server)

        var notices: [PlayAutoBindNotice] = []
        model.playAutoBoundEvents
            .sink { notices.append($0) }
            .store(in: &cancellables)

        model.input.slots = [GameControllerInput.Slot(
            id: "gc:pad1",
            name: "DualSense",
            capabilities: .none,
            battery: nil,
            family: .dualSense
        )]
        model.screen.snapshots[server.id] = PcScreenSnapshot(
            connectionId: server.id,
            access: ScreenAccessFacts(hostScreenPresent: true, hostScreenSupported: true, screenGranted: true),
            state: ScreenStateResponse(
                apps: [ScreenApp(id: "steam-bp", kind: .steamBigPicture, name: "Steam Big Picture", running: false, closing: false)],
                video: .cast(target: "cast:tv1", name: "Living room TV", sentBy: .selfDevice)
            )
        )

        model.playApp(connectionId: server.id, appId: "steam-bp")

        XCTAssertEqual(notices.count, 1)
        XCTAssertEqual(notices[0].pcName, "Den")
        XCTAssertEqual(notices[0].controllerNames, ["DualSense"])
        XCTAssertEqual(notices[0].slotIds, ["gc:pad1"])
        XCTAssertEqual(model.hub.bindings["gc:pad1"], server.id)

        model.undoAutoBind(slotIds: notices[0].slotIds)
        XCTAssertNil(model.hub.bindings["gc:pad1"])
    }

    func testAutoBindDoesNotEmitToastWhenPlayWindowOpensHere() {
        let server = DiscoveredServer(name: "Den", ip: "192.0.2.10", machineId: "den")
        let model = makeModel(server: server)

        var notices: [PlayAutoBindNotice] = []
        model.playAutoBoundEvents
            .sink { notices.append($0) }
            .store(in: &cancellables)

        model.input.slots = [GameControllerInput.Slot(
            id: "gc:pad1",
            name: "DualSense",
            capabilities: .none,
            battery: nil,
            family: .dualSense
        )]
        model.screen.snapshots[server.id] = PcScreenSnapshot(
            connectionId: server.id,
            access: ScreenAccessFacts(hostScreenPresent: true, hostScreenSupported: true, screenGranted: true),
            state: ScreenStateResponse(video: .none)
        )

        model.playApp(connectionId: server.id, appId: "desktop")

        XCTAssertEqual(model.hub.bindings["gc:pad1"], server.id)
        XCTAssertTrue(notices.isEmpty, "Card does not stay in view when Play window opens here")
    }
}
