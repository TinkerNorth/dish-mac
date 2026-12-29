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

    private func makeModel(server: DiscoveredServer, lifecycle: LifecycleSignals = .none) -> AppContainer {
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
        return AppContainer(
            store: store,
            lifecycle: lifecycle,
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

    func testShowScreenOnCastAndShowScreenHereAutoBindControllers() {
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

        model.showScreenOnCast(connectionId: server.id, targetId: "cast:tv1")
        XCTAssertEqual(model.hub.bindings["gc:pad1"], server.id)
        XCTAssertEqual(notices.count, 1)

        model.unbind(slotId: "gc:pad1")
        notices.removeAll()
        model.showScreenHere(connectionId: server.id)
        XCTAssertEqual(model.hub.bindings["gc:pad1"], server.id)
        XCTAssertTrue(notices.isEmpty)
    }

    func testResignActiveCloseAndMinimizeDeactivateScreenAndCancelPendingTilePress() {
        let server = DiscoveredServer(name: "Den", ip: "192.0.2.10", machineId: "den")
        let didResign = PassthroughSubject<Void, Never>()
        let didBecome = PassthroughSubject<Void, Never>()
        let didMin = PassthroughSubject<Void, Never>()
        let didDemin = PassthroughSubject<Void, Never>()
        let model = makeModel(
            server: server,
            lifecycle: LifecycleSignals(
                willSleep: Empty().eraseToAnyPublisher(),
                didWake: Empty().eraseToAnyPublisher(),
                didBecomeActive: didBecome.eraseToAnyPublisher(),
                didResignActive: didResign.eraseToAnyPublisher(),
                didMiniaturize: didMin.eraseToAnyPublisher(),
                didDeminiaturize: didDemin.eraseToAnyPublisher()
            )
        )

        var delivered: [SoundEndedMessage] = []
        model.screenSoundEndedEvents.sink { delivered.append($0) }.store(in: &cancellables)

        model.windowAppeared()
        model.screen.pendingTilePress = (server.id, "steam-bp")

        didResign.send(())
        XCTAssertFalse(model.screen.isAppActive)
        XCTAssertNil(model.screen.pendingTilePress, "resigning active must cancel pending tile press")

        model.screen.deliverSoundEndedToast(.anotherDeviceTookSound)
        XCTAssertTrue(delivered.isEmpty, "toast must wait until Dish returns to view")
        XCTAssertEqual(model.screen.pendingSoundEndedToast, .anotherDeviceTookSound)

        didBecome.send(())
        XCTAssertTrue(model.screen.isAppActive)
        XCTAssertEqual(delivered, [.anotherDeviceTookSound])

        model.windowDisappeared()
        XCTAssertFalse(model.screen.isAppActive)
        model.windowAppeared()
        XCTAssertTrue(model.screen.isAppActive)

        didMin.send(())
        XCTAssertFalse(model.screen.isAppActive)
        didDemin.send(())
        XCTAssertTrue(model.screen.isAppActive)
    }
}
