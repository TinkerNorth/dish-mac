// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishKernelProbes
import DishTestSupport
import Foundation
import XCTest
@testable import DishEngine

/// X-21:
/// 1. Saved bindings in both Satellite and Moonlight are keyed by pad identity
///    (never connection order), so reversing attachment order restores each pad
///    to its own PC.
/// 2. Active rumble motors stop with `(0, 0, 0)` on session end, unbind, rumble
///    toggle off, and app quit (for both Satellite and Moonlight).
@MainActor
final class RumbleAndBindingIdentityTests: XCTestCase {

    private struct RumbleCall: Equatable, Sendable {
        let slotId: String
        let strong: UInt16
        let weak: UInt16
        let durationMs: UInt16
    }

    private final class StubDirectOutput: DirectOutput, @unchecked Sendable {
        let calls = TestLockedBox<[(UInt16, UInt16, UInt16)]>([], name: "test.directOutput.rumble")

        func claimed() {}
        func controllerConnected() {}
        func controllerLeft() {}
        func release() {}
        func deviceGone() {}
        func releaseNow() {}

        func rumble(strong: UInt16, weak: UInt16, durationMs: UInt16) {
            calls.mutate { $0.append((strong, weak, durationMs)) }
        }
    }

    func testSavedBindingsAreKeyedByPadIdentityNotConnectionOrder() {
        let defaults = makeDefaults()
        let store = ConnectionStore(defaults: defaults, keyStore: InMemoryKeyStore())
        let moonStore = MoonlightHostStore(defaults: defaults)

        let satA = DiscoveredServer(name: "Den", ip: "192.0.2.10", machineId: "sat-a")
        let moonB = MoonlightHost(name: "Study", address: "192.0.2.20", uniqueId: "moon-b")
        store.remember(satA)
        moonStore.put(RememberedMoonlightHost(host: moonB, paired: true))

        // Save DualSense -> Satellite A, Xbox -> Moonlight B (by pad identity).
        store.bindingMemory.remember(RememberedSatelliteBinding(slotId: "gc:sony:dualsense", satelliteId: satA.id, emulatedType: nil))
        moonStore.putBinding(RememberedMoonlightBinding(slotId: "gc:microsoft:xbox", hostId: moonB.id, controllerType: 0))

        // Re-create stores on fresh launch and attach controllers in REVERSE order (Xbox first, DualSense second).
        let freshStore = ConnectionStore(defaults: defaults, keyStore: InMemoryKeyStore())
        let freshMoon = MoonlightHostStore(defaults: defaults)
        let wifi = WifiConnectionManager(store: freshStore)
        let moonlight = MoonlightConnectionManager(
            store: freshMoon,
            gateway: ScriptedMoonlightGateway(),
            identity: nil,
            edges: FakeMoonlightEdges()
        )
        let hub = ConnectionHub(wifi: wifi, store: freshStore, moonlight: moonlight, ticker: ManualTicker())
        _ = wifi.pooledConnection(for: satA)

        // Attach controllers in REVERSE order (Xbox first, DualSense second).
        let reversedSlots = [
            GameControllerInput.Slot(id: "gc:microsoft:xbox", name: "Xbox Wireless Controller", family: .xbox),
            GameControllerInput.Slot(id: "gc:sony:dualsense", name: "DualSense Wireless Controller", family: .dualSense)
        ]
        let due = hub.takeDueStandingBindings(
            present: Set(reversedSlots.map(\.id)),
            satellites: Set(wifi.connections.keys),
            hosts: Set(moonlight.rememberedHosts.map(\.id))
        )
        let bySlot = Dictionary(uniqueKeysWithValues: due.map { ($0.slotId, $0.connectionId) })
        XCTAssertEqual(bySlot["gc:sony:dualsense"], satA.id, "DualSense must restore to Satellite A regardless of attach order")
        XCTAssertEqual(bySlot["gc:microsoft:xbox"], moonB.id, "Xbox must restore to Moonlight B regardless of attach order")
    }

    func testSatelliteRumbleStopsOnUnbindAndOnSessionEnd() async {
        let recorded = TestLockedBox<[RumbleCall]>([], name: "test.x21.satRumble")
        let queue = DispatchQueue(label: "test.x21.sat.feedback")
        let actuators = FeedbackActuators(
            rumble: { slotId, strong, weak, durationMs in
                recorded.mutate { $0.append(RumbleCall(slotId: slotId, strong: strong, weak: weak, durationMs: durationMs)) }
            },
            lightbar: { _, _, _, _ in },
            triggerEffects: { _, _ in },
            playerLeds: { _, _ in }
        )
        let feedback = PadFeedback(actuators: actuators, queue: queue)
        let router = ReturnPathRouter(feedback: feedback)

        let server = DiscoveredServer(name: "Den", ip: "192.0.2.30", machineId: "sat-rumble")
        let conn = WifiConnection(id: server.id, server: server)
        conn.markConnecting()
        conn.markConnected(client: SatelliteClient(), connectionId: "c-1", epoch: 1, hooks: SessionHooks())
        router.wire([conn.id: conn])

        let routeEntry = Route(sink: NullInputSink(), flags: ForwardingFlags(rumble: true))
        let boundSnap = RoutingSnapshot(
            bySlot: ["pad-1": routeEntry],
            bySatellitePad: [SatellitePadKey(connectionId: conn.id, controllerIndex: 0): BoundSlotRoute(slotId: "pad-1", flags: ForwardingFlags(rumble: true))]
        )
        router.route(boundSnap, global: ForwardingFlags())

        // 1. Active rumble -> unbind stops motor with (0, 0, 0).
        feedback.pad(for: "pad-1").post(rumble: RumbleCommand(controllerIndex: 0, strongMagnitude: 40000, weakMagnitude: 20000, durationMs: 1200))
        queue.sync {}
        XCTAssertEqual(recorded.get().last, RumbleCall(slotId: "pad-1", strong: 40000, weak: 20000, durationMs: 1200))

        router.route(RoutingSnapshot(), global: ForwardingFlags())
        queue.sync {}
        XCTAssertEqual(
            recorded.get().last,
            RumbleCall(slotId: "pad-1", strong: 0, weak: 0, durationMs: 0),
            "X-21: unbinding a rumbling Satellite pad must stop rumble with (0, 0, 0)"
        )

        // 2. Rebind, start rumble again -> session end stops motor with (0, 0, 0).
        router.route(boundSnap, global: ForwardingFlags())
        feedback.pad(for: "pad-1").post(rumble: RumbleCommand(controllerIndex: 0, strongMagnitude: 50000, weakMagnitude: 0, durationMs: 1500))
        queue.sync {}
        XCTAssertEqual(recorded.get().last?.strong, 50000)

        conn.markDisconnected()
        queue.sync {}
        XCTAssertEqual(
            recorded.get().last,
            RumbleCall(slotId: "pad-1", strong: 0, weak: 0, durationMs: 0),
            "X-21: Satellite session end must stop active rumble with (0, 0, 0)"
        )
    }

    func testMoonlightRumbleStopsOnUnbindAndOnSessionEndAndClearsMix() async {
        let recorded = TestLockedBox<[RumbleCall]>([], name: "test.x21.moonRumble")
        let table = RoutingTable()
        let gate = ForwardingGate()
        let actuators = MoonlightFeedbackActuators(
            rumble: { slotId, strong, weak, durationMs in
                recorded.mutate { $0.append(RumbleCall(slotId: slotId, strong: strong, weak: weak, durationMs: durationMs)) }
            },
            lightbar: { _, _, _, _ in }
        )
        let router = MoonlightFeedbackRouter(actuators: actuators, gate: gate, table: table)

        let conn = MoonlightConnection(id: "moonlight:192.0.2.40", host: MoonlightHost(name: "PC", address: "192.0.2.40"))
        let ps = MoonlightAnnouncedPad(type: MoonlightControllerType.playStation, capabilities: 0xFF, supportedButtons: 0x10F7FF)
        _ = conn.acquirePad("pad-m", as: ps)
        var snap = RoutingSnapshot()
        snap.bySlot["pad-m"] = Route(sink: MoonlightPadSink(link: conn.link, slotId: "pad-m"), flags: ForwardingFlags(rumble: true))
        table.set(snap)
        router.wire([conn.id: conn])

        // 1. Start both body + trigger rumble, then unbind -> stops with (0, 0, 0) and clears mix.
        conn.receive(.rumble(controller: 0, low: 12000, high: 8000))
        conn.receive(.rumbleTriggers(controller: 0, left: 25000, right: 0))
        try? await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(recorded.get().last?.strong, 25000)

        _ = conn.releasePad("pad-m")
        try? await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(
            recorded.get().last,
            RumbleCall(slotId: "pad-m", strong: 0, weak: 0, durationMs: 0),
            "X-21: Moonlight unbind must stop rumble and clear mix"
        )

        // 2. Re-acquire + enter streaming, rumble, then end session (.stopRequested) -> stops with (0, 0, 0).
        _ = conn.acquirePad("pad-m", as: ps)
        _ = conn.apply(.startRequested)
        _ = conn.apply(.serverInfoOk(paired: true, remembered: true, identityChanged: false))
        _ = conn.apply(.launchOk)
        _ = conn.apply(.rtspReady)
        while case .rtsp = conn.phase {
            _ = conn.apply(.rtspStepOk)
        }
        _ = conn.apply(.controlConnected)
        XCTAssertTrue(conn.isStreaming)

        conn.receive(.rumble(controller: 0, low: 30000, high: 15000))
        try? await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(recorded.get().last?.strong, 30000)

        _ = conn.apply(.stopRequested)
        try? await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(
            recorded.get().last,
            RumbleCall(slotId: "pad-m", strong: 0, weak: 0, durationMs: 0),
            "X-21: Moonlight session end must stop active rumble with (0, 0, 0)"
        )
    }

    func testPrepareToQuitStopsActiveDirectAndFeedbackRumble() {
        let defaults = makeDefaults()
        let store = ConnectionStore(defaults: defaults, keyStore: InMemoryKeyStore())
        let container = AppContainer(store: store, defaults: defaults, ticker: ManualTicker())
        defer { container.shutdown() }

        let direct = StubDirectOutput()
        container.runtime.input.padActuators.fileOutput(direct, for: "hid:054c:0ce6:1")
        container.runtime.input.feedback.pad(for: "hid:054c:0ce6:1").post(
            rumble: RumbleCommand(controllerIndex: 0, strongMagnitude: 50000, weakMagnitude: 40000, durationMs: 1500)
        )
        container.runtime.input.padActuators.queue.sync {}
        XCTAssertEqual(direct.calls.get().last?.0, 50000)

        container.coordinators.lifecycle.prepareToQuit()
        XCTAssertEqual(direct.calls.get().last?.0, 0, "X-21: prepareToQuit must stop every active rumble motor before process exit")
        XCTAssertEqual(direct.calls.get().last?.1, 0)
        XCTAssertEqual(direct.calls.get().last?.2, 0)
    }
}

private final class NullInputSink: InputSink, @unchecked Sendable {
    func sendReport(_: GamepadReport) {}
    func sendMotion(_: MotionSample, timestampDeltaUs _: UInt32) {}
    func sendTouchpad(sample _: TouchpadSample, eventTimeMs _: UInt32, scrollV _: Int16) {}
    func sendBattery(level _: UInt8, status _: BatteryStatus) {}
}
