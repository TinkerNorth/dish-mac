// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import XCTest
@testable import DishEngine

/// Twin-slot logical identity stability across Nintendo Standard <-> Direct swaps,
/// sibling unplugs, and multi-slot wireless receivers sharing one USB device.
@MainActor
final class TwinSlotIdentityTests: XCTestCase {

    private var defaults: UserDefaults!
    private var defaultsName: String!
    private var host: FakePathHost!
    private var scheduler: ManualPathScheduler!
    private var paths: InputPaths!
    private var migrations: [(old: String, new: String, identity: LogicalPadIdentity)] = []

    override func setUp() async throws {
        try await super.setUp()
        defaultsName = "dish.test.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: defaultsName)
        host = FakePathHost()
        scheduler = ManualPathScheduler()
        let choices = UsbPathChoiceStore(defaults: defaults)
        choices.setChoice(.direct, vendorId: 0x28DE, productId: 0x1142)
        paths = InputPaths(choices: choices, remaps: JoystickRemapStore(defaults: defaults), scheduler: scheduler)
        paths.host = host
        migrations = []
        paths.onTwinSlotMigrated = { [weak self] oldId, newId, identity in
            self?.migrations.append((oldId, newId, identity))
        }
    }

    override func tearDown() async throws {
        paths = nil
        host = nil
        scheduler = nil
        defaults.removePersistentDomain(forName: defaultsName)
        try await super.tearDown()
    }

    func testNintendoCarrierToDirectSwapFiresTwinMigrationInsideSlotBatch() throws {
        let gcId = "gc:switch-1"
        _ = paths.gameControllerAttached(id: gcId, name: "Pro Controller", category: "Switch Pro Controller", hasRumble: true)
        let padKey = "hid:057e:2009"
        _ = try attachSwitchPro(padKey: padKey)
        scheduler.advance(ms: 200)

        XCTAssertEqual(host.directSlots[padKey]?.id, padKey)
        XCTAssertTrue(paths.pick(slotId: padKey, .standard))
        XCTAssertEqual(migrations.last?.old, padKey)
        XCTAssertEqual(migrations.last?.new, gcId)
        XCTAssertTrue(paths.pick(slotId: gcId, .direct))
        XCTAssertEqual(migrations.last?.old, gcId)
        XCTAssertEqual(migrations.last?.new, padKey)
        XCTAssertEqual(migrations.last?.identity.vendorId, 0x057E)
    }

    func testMultiSlotWirelessReceiverSlotsNeverCollideOrFireBogusTwinMigrations() throws {
        let dongle = UsbDeviceListing(registryId: 4242, interfaces: [])
        let slot0 = "hid:28de:1142"
        let slot1 = "hid:28de:1142#1"
        let lane0 = try attachReceiverSlot(slot0, dongle: dongle)
        let lane1 = try attachReceiverSlot(slot1, dongle: dongle)
        scheduler.advance(ms: 200)
        feedReport(wirelessLinkPacket(connected: true), to: lane0)
        feedReport(wirelessLinkPacket(connected: true), to: lane1)
        paths.directLinkChanged(slot0)
        paths.directLinkChanged(slot1)

        let id0 = try XCTUnwrap(paths.state[slot0]?.logicalIdentity)
        let id1 = try XCTUnwrap(paths.state[slot1]?.logicalIdentity)
        XCTAssertNotEqual(id0, id1)
        XCTAssertEqual(id0.unitKey, "usb:4242:slot:0")
        XCTAssertEqual(id1.unitKey, "usb:4242:slot:1")
        XCTAssertEqual(paths.lastVisibleByIdentity[id0], slot0)
        XCTAssertEqual(paths.lastVisibleByIdentity[id1], slot1)
        XCTAssertTrue(migrations.isEmpty)

        // Link drop on slot 0 must keep slot 1's identity untouched and emit no migrations.
        feedReport(wirelessLinkPacket(connected: false), to: lane0)
        paths.directLinkChanged(slot0)
        XCTAssertEqual(paths.state[slot1]?.logicalIdentity, id1)
        XCTAssertEqual(paths.lastVisibleByIdentity[id1], slot1)
        XCTAssertNil(paths.lastVisibleByIdentity[id0])
        XCTAssertTrue(migrations.isEmpty)
    }

    func testNintendoPadZeroUnplugPreservesPadOneIdentityAndEmitsNoMigration() throws {
        let (gc0, gc1) = ("gc:switch-1", "gc:switch-2")
        let (pad0, pad1) = ("hid:057e:2009", "hid:057e:2009#1")
        _ = paths.gameControllerAttached(id: gc0, name: "Pro Controller", category: "Switch Pro Controller", hasRumble: true)
        _ = paths.gameControllerAttached(id: gc1, name: "Pro Controller #1", category: "Switch Pro Controller", hasRumble: true)
        _ = try attachSwitchPro(padKey: pad0)
        _ = try attachSwitchPro(padKey: pad1)
        scheduler.advance(ms: 200)

        let id0 = try XCTUnwrap(paths.state[pad0]?.logicalIdentity)
        let id1 = try XCTUnwrap(paths.state[pad1]?.logicalIdentity)
        XCTAssertNotEqual(id0, id1)
        XCTAssertEqual(id0.unitKey, "unit:0")
        XCTAssertEqual(id1.unitKey, "unit:1")
        migrations.removeAll()

        // Unplugging Pad 0 (Direct then carrier) must never renumber Pad 1 or fire a migration.
        paths.hidPadRemoved(slotId: pad0)
        XCTAssertEqual(paths.state[pad1]?.logicalIdentity, id1)
        paths.gameControllerDetached(id: gc0, name: "Pro Controller")
        XCTAssertEqual(paths.state[pad1]?.logicalIdentity, id1)
        XCTAssertEqual(paths.lastVisibleByIdentity, [id1: pad1])
        XCTAssertTrue(migrations.isEmpty)

        // Switching surviving Pad 1 to Standard must keep Pad 1's unit identity and slot mapping.
        XCTAssertTrue(paths.pick(slotId: pad1, .standard))
        XCTAssertEqual(paths.state[gc1]?.logicalIdentity, id1)
        XCTAssertEqual(migrations.last?.old, pad1)
        XCTAssertEqual(migrations.last?.new, gc1)
        XCTAssertEqual(migrations.last?.identity, id1)
    }

    private func attachSwitchPro(padKey: String) throws -> HidPadLane {
        let candidate = try DirectFixtures.candidate(DirectFixtures.nintendoProperties(productId: 0x2009))
        let wiring = HidPadWiring(processor: GamepadInputProcessor(), notify: { _, _ in }, battery: { _, _ in })
        let lane = DirectFixtures.lane(candidate, slotId: padKey, wiring: wiring)
        paths.hidPadArrived(HidPadArrival(slotId: padKey, lane: lane, probe: GameControllerProbe { true }))
        return lane
    }

    private func attachReceiverSlot(_ slotId: String, dongle: UsbDeviceListing) throws -> HidPadLane {
        let props = DirectFixtures.valveProperties(productId: 0x1142, interfaceNumber: 1)
        let candidate = try DirectFixtures.candidate(props).with(usbDevice: dongle)
        let wiring = HidPadWiring(processor: GamepadInputProcessor(), notify: { _, _ in }, battery: { _, _ in })
        let lane = DirectFixtures.lane(candidate, slotId: slotId, wiring: wiring)
        paths.hidPadArrived(HidPadArrival(slotId: slotId, lane: lane, probe: GameControllerProbe { false }))
        return lane
    }

    private func wirelessLinkPacket(connected: Bool) -> [UInt8] {
        var packet = [UInt8](repeating: 0, count: 64)
        packet[0] = 0x01
        packet[2] = 0x03
        packet[3] = 0x01
        packet[4] = connected ? 0x02 : 0x01
        return packet
    }
}
