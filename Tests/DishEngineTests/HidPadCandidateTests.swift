// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import GameController
import IOKit.hid
import XCTest
@testable import DishEngine

/// Which devices the Direct reader reads, from fake IOKit properties: the
/// Nintendo models by identity, any other gamepad by its descriptor, and
/// nothing synthetic, unnamed by the table from Nintendo, or not a pad.
final class HidPadCandidateTests: XCTestCase {

    func testTheN64PadIsReadByItsModelWithASwitchDecoder() throws {
        let candidate = try DirectFixtures.candidate(DirectFixtures.nintendoProperties(productId: 0x2019))
        XCTAssertEqual(candidate.decoder, .switchReport(.n64))
        XCTAssertEqual(candidate.name, "Nintendo N64 Online Controller", "the model's name, not IOKit's")
        XCTAssertEqual(candidate.family, .nintendo)
        XCTAssertEqual(candidate.transport, .usb)
        XCTAssertFalse(candidate.layoutGuessed, "a Switch table is never a guess")
        XCTAssertEqual(laneKindWord(candidate.decoder), "switch-n64")
    }

    func testTheProAndTheSnesPadTakeTheirOwnTables() throws {
        let pro = try DirectFixtures.candidate(DirectFixtures.nintendoProperties(productId: 0x2009))
        let snes = try DirectFixtures.candidate(DirectFixtures.nintendoProperties(productId: 0x2017))
        XCTAssertEqual(pro.decoder, .switchReport(.pro))
        XCTAssertEqual(snes.decoder, .switchReport(.snes))
    }

    func testASyntheticDeviceIsNeverRead() {
        var properties = DirectFixtures.nintendoProperties(productId: 0x2019)
        properties[kIOHIDGCSyntheticDeviceKey] = true
        XCTAssertNil(hidPadCandidate(properties))
    }

    func testJoyConsAndTheGripStayWithMacOSEvenWithAGamepadDescriptor() {
        for productId in [0x2006, 0x2007, 0x200E] {
            var properties = DirectFixtures.gamepadProperties(vendorId: 0x057E, productId: productId)
            properties[kIOHIDProductKey] = "Joy-Con"
            XCTAssertNil(hidPadCandidate(properties), String(format: "057e:%04x", productId))
        }
    }

    func testAnUnknownGamepadIsReadByItsDescriptorAndItsLayoutIsGuessed() throws {
        let candidate = try DirectFixtures.candidate(DirectFixtures.gamepadProperties())
        guard case let .hidGamepad(layout) = candidate.decoder else { return XCTFail("a descriptor-read pad") }
        XCTAssertEqual(layout.order, .western)
        XCTAssertEqual(layout.buttonCount, 10)
        XCTAssertTrue(candidate.layoutGuessed)
        XCTAssertEqual(candidate.name, "Generic Pad", "no model: IOKit's product string")
        XCTAssertEqual(candidate.family, .other)
        XCTAssertEqual(laneKindWord(candidate.decoder), "hid-western")
    }

    func testAVerifiedModelReadsInItsOwnOrderAndIsNoGuess() throws {
        let candidate = try DirectFixtures.candidate(DirectFixtures.gamepadProperties(vendorId: 0x2DC8, productId: 0x5006))
        guard case let .hidGamepad(layout) = candidate.decoder else { return XCTFail("a descriptor-read pad") }
        XCTAssertEqual(layout.order, .eightBitDo)
        XCTAssertFalse(candidate.layoutGuessed)
        XCTAssertEqual(candidate.name, "8BitDo M30 (D-input)")
    }

    func testAPadOfAnUnlistedModelFromAVerifiedVendorIsStillAGuess() throws {
        let candidate = try DirectFixtures.candidate(DirectFixtures.gamepadProperties(vendorId: 0x2DC8, productId: 0x9999))
        XCTAssertTrue(candidate.layoutGuessed)
    }

    func testAnXusbModelIsLeftToTheXusbReaderWhateverHidDeviceItShows() {
        XCTAssertNil(hidPadCandidate(DirectFixtures.gamepadProperties(vendorId: 0x2DC8, productId: 0x310B)))
    }

    func testADeviceWithoutAGameUsageOrADescriptorIsLeftAlone() {
        var keyboard = DirectFixtures.gamepadProperties()
        keyboard[kIOHIDPrimaryUsageKey] = 0x06
        XCTAssertNil(hidPadCandidate(keyboard), "a keyboard usage")
        var silent = DirectFixtures.gamepadProperties()
        silent.removeValue(forKey: kIOHIDReportDescriptorKey)
        XCTAssertNil(hidPadCandidate(silent), "no descriptor to read")
        let nothingPadLike = DirectFixtures.gamepadProperties(descriptor: [0x05, 0x01, 0x09, 0x05, 0xA1, 0x01, 0xC0])
        XCTAssertNil(hidPadCandidate(nothingPadLike), "a descriptor with no axis, hat or button")
    }

    func testAGameUsageListedOnlyInTheUsagePairsCounts() {
        var properties = DirectFixtures.gamepadProperties()
        properties.removeValue(forKey: kIOHIDPrimaryUsageKey)
        properties[kIOHIDDeviceUsagePairsKey] = [[kIOHIDDeviceUsagePageKey: 0x01, kIOHIDDeviceUsageKey: 0x04]]
        XCTAssertNotNil(hidPadCandidate(properties))
    }

    func testTheReportBufferIsTheLargestReportButNeverUnderSixtyFourBytes() throws {
        var large = DirectFixtures.nintendoProperties(productId: 0x2009)
        large[kIOHIDMaxInputReportSizeKey] = 362
        XCTAssertEqual(try DirectFixtures.candidate(large).reportCapacity, 362)
        XCTAssertEqual(try DirectFixtures.candidate(DirectFixtures.gamepadProperties()).reportCapacity, 64)
    }

    func testAPadWithNoProductStringIsNamedByItsUsbIdentity() throws {
        var properties = DirectFixtures.gamepadProperties()
        properties.removeValue(forKey: kIOHIDProductKey)
        XCTAssertEqual(try DirectFixtures.candidate(properties).name, "1234:5678")
    }

    func testTheMatchingNamesEachModelReadByIdentityAndEveryGameUsageNeverSynthetic() {
        let matching = hidPadMatching()
        let products = matching.compactMap { $0[kIOHIDProductIDKey] as? Int }
        XCTAssertEqual(
            Set(products), [0x2009, 0x2019, 0x2017, 0x1102, 0x1142, 0x1106, 0x1302, 0x1304, 0x1305, 0x1303], "Nintendo's and Valve's"
        )
        let usages = matching.compactMap { $0[kIOHIDDeviceUsageKey] as? Int }
        XCTAssertEqual(Set(usages), [0x04, 0x05])
        XCTAssertTrue(matching.allSatisfy { $0[kIOHIDGCSyntheticDeviceKey] as? Bool == false })
    }

    func testVirtualHidAndMultiAxisSpaceMouseDevicesAreRejected() {
        var virtual = DirectFixtures.gamepadProperties()
        virtual[kIOHIDTransportKey] = "Virtual"
        XCTAssertNil(hidPadCandidate(virtual), "virtual HID devices must not be adopted")

        var karabiner = DirectFixtures.gamepadProperties()
        karabiner[kIOHIDManufacturerKey] = "Karabiner DriverKit VirtualHIDDevice"
        XCTAssertNil(hidPadCandidate(karabiner), "Karabiner virtual devices must be rejected")

        var spaceMouse = DirectFixtures.gamepadProperties()
        spaceMouse[kIOHIDPrimaryUsageKey] = 0x08
        XCTAssertNil(hidPadCandidate(spaceMouse), "Multi-Axis Controller usage 0x08 (SpaceMouse) must be rejected")
    }

    // MARK: - Slot ids

    func testIdenticalPadsTakeTheLowestFreeOrdinal() {
        let base = directSlotBase(vendorId: 0x057E, productId: 0x2019)
        XCTAssertEqual(base, "hid:057e:2019")
        XCTAssertEqual(lowestFreeSlotId(base: base, taken: []), base)
        XCTAssertEqual(lowestFreeSlotId(base: base, taken: [base]), "\(base)#1")
        XCTAssertEqual(lowestFreeSlotId(base: base, taken: [base, "\(base)#2"]), "\(base)#1")
        XCTAssertEqual(lowestFreeSlotId(base: base, taken: [base, "\(base)#1"]), "\(base)#2")
    }

    // MARK: - GameController's answer

    func testAYesSettlesAtOnceAndANoOnlyAfterTheLastCheck() {
        XCTAssertEqual(settledSupport(supported: true, attempt: 1), .shows)
        XCTAssertEqual(settledSupport(supported: false, attempt: 1), .pending)
        XCTAssertEqual(settledSupport(supported: false, attempt: GameControllerSettle.checks - 1), .pending)
        XCTAssertEqual(settledSupport(supported: false, attempt: GameControllerSettle.checks), .doesNotShow)
        let windowMs = GameControllerSettle.intervalMs * (GameControllerSettle.checks - 1)
        XCTAssertEqual(windowMs, 30, "about 30 ms, as SDL waits")
    }

    func testACandidateCarriesItsVersionAndItsDescriptorsFingerprint() throws {
        var properties = DirectFixtures.gamepadProperties()
        properties[kIOHIDVersionNumberKey] = 0x0210
        let candidate = try DirectFixtures.candidate(properties)
        XCTAssertEqual(candidate.detail.versionNumber, 0x0210)
        XCTAssertNil(candidate.detail.descriptorSha256, "Diagnostics fingerprints the raw USB descriptors")
        XCTAssertNil(candidate.detail.interfaces, "the reader reads the IORegistry as it opens the device")
        XCTAssertNil(candidate.usbDeviceId)
    }

    func testTheUsbDeviceAboveACandidateGivesItsInterfacesAndItsEntry() throws {
        let listing = UsbDeviceListing(registryId: 77, interfaces: XusbFixtures.interfaces)
        let candidate = try DirectFixtures.candidate(DirectFixtures.gamepadProperties()).with(usbDevice: listing)
        XCTAssertEqual(candidate.usbDeviceId, 77)
        XCTAssertEqual(candidate.detail.interfaces?.map(\.number), [0, 1, 2, 3])
        XCTAssertNil(try DirectFixtures.candidate(DirectFixtures.gamepadProperties()).with(usbDevice: nil).detail.interfaces)
    }

    func testTheReaderAsksIOKitForTheVersion() {
        XCTAssertTrue(hidPadPropertyKeys.contains(kIOHIDVersionNumberKey))
        XCTAssertTrue(hidPadPropertyKeys.contains(kIOHIDReportDescriptorKey))
    }

    func testTheTransportWordsInADevcapsLine() {
        XCTAssertEqual(transportWord(.usb), "usb")
        XCTAssertEqual(transportWord(.bluetooth(.classic)), "bluetooth")
        XCTAssertEqual(transportWord(.other("SPI")), "SPI")
        XCTAssertEqual(transportWord(.unknown), "unknown")
    }

    // MARK: - Valve's controllers

    func testThe2015PadIsReadOnItsVendorInterfaceAndNeverItsKeyboardOrMouse() throws {
        let pad = try DirectFixtures.candidate(DirectFixtures.valveProperties(productId: 0x1102, interfaceNumber: 2))
        XCTAssertEqual(pad.decoder, .steamController)
        XCTAssertEqual(pad.name, "Valve Steam Controller")
        XCTAssertEqual(pad.family, .other)
        XCTAssertFalse(pad.layoutGuessed)
        XCTAssertFalse(pad.receiver)
        XCTAssertFalse(pad.needsInputMonitoring, "a vendor interface opens with no permission")
        XCTAssertEqual(laneKindWord(pad.decoder), "steam-2015")
        XCTAssertNil(hidPadCandidate(DirectFixtures.valveProperties(productId: 0x1102, usagePage: 0x01, usage: 0x06, interfaceNumber: 1)))
        XCTAssertNil(hidPadCandidate(DirectFixtures.valveProperties(productId: 0x1102, usagePage: 0x01, usage: 0x02, interfaceNumber: 0)))
    }

    func testThe2015DongleIsAReceiver() throws {
        let slot = try DirectFixtures.candidate(DirectFixtures.valveProperties(productId: 0x1142, interfaceNumber: 1))
        XCTAssertEqual(slot.decoder, .steamController)
        XCTAssertTrue(slot.receiver, "a slot holds a controller only while one is connected")
    }

    func testThe2026PadsUnifiedInterfaceIsReadAndSaysItNeedsInputMonitoring() throws {
        let properties = DirectFixtures.valveProperties(productId: 0x1302, usagePage: 0x01, usage: 0x06, requiresInputMonitoring: true)
        let pad = try DirectFixtures.candidate(properties)
        XCTAssertEqual(pad.decoder, .steamTriton)
        XCTAssertEqual(pad.name, "Valve Steam Controller (2026)")
        XCTAssertTrue(pad.needsInputMonitoring, "its keyboard and mouse share the interface, so macOS asks first")
        XCTAssertEqual(laneKindWord(pad.decoder), "steam-2026")
    }

    func testA2026ReceiverIsReadOnItsSlotsAndNeverItsPogoPins() throws {
        let slot = try DirectFixtures.candidate(DirectFixtures.valveProperties(productId: 0x1304, interfaceNumber: 3))
        XCTAssertEqual(slot.decoder, .steamTriton)
        XCTAssertTrue(slot.receiver)
        XCTAssertNil(hidPadCandidate(DirectFixtures.valveProperties(productId: 0x1304, usage: 0x0002, interfaceNumber: 6)))
        XCTAssertNil(hidPadCandidate(DirectFixtures.valveProperties(productId: 0x1305, interfaceNumber: 0)))
    }

    /// A Steam Controller's one HID device over Bluetooth LE, its keyboard first.
    private func bluetoothValveProperties(productId: Int) -> [String: Any] {
        DirectFixtures.valveProperties(
            productId: productId,
            usagePage: 0x01,
            usage: 0x06,
            transport: kIOHIDTransportBluetoothLowEnergyValue,
            requiresInputMonitoring: true
        )
    }

    func testThe2015PadOverBluetoothIsOneDeviceReadByItsSegmentsOnceMacOSAllowsInputMonitoring() throws {
        let pad = try DirectFixtures.candidate(bluetoothValveProperties(productId: 0x1106))
        XCTAssertEqual(pad.decoder, .steamControllerBle)
        XCTAssertEqual(pad.name, "Valve Steam Controller (Bluetooth)")
        XCTAssertEqual(pad.transport, .bluetooth(.le), "IOKit's word names the LE link")
        XCTAssertTrue(pad.needsInputMonitoring, "its keyboard and mouse share the device")
        XCTAssertFalse(pad.receiver)
        XCTAssertFalse(pad.capturable)
        XCTAssertEqual(pad.steamPlan, SteamPlan(generation: .originalOverBluetooth, receiver: false))
        XCTAssertEqual(laneKindWord(pad.decoder), "steam-2015-ble")
        XCTAssertEqual(directSlotBase(vendorId: pad.vendorId, productId: pad.productId), "hid:28de:1106", "never its cable's 1102")
    }

    func testThe2026PadOverBluetoothIsReadAsOnItsCable() throws {
        let pad = try DirectFixtures.candidate(bluetoothValveProperties(productId: 0x1303))
        XCTAssertEqual(pad.decoder, .steamTriton)
        XCTAssertEqual(pad.name, "Valve Steam Controller (2026, Bluetooth)")
        XCTAssertTrue(pad.needsInputMonitoring)
        XCTAssertEqual(pad.steamPlan, SteamPlan(generation: .triton, receiver: false))
        XCTAssertEqual(directSlotBase(vendorId: pad.vendorId, productId: pad.productId), "hid:28de:1303", "never its cable's 1302")
    }

    func testOnlyAValveDeviceNeedsAWriterOfItsOwn() throws {
        let steam = try DirectFixtures.candidate(DirectFixtures.valveProperties(productId: 0x1102, interfaceNumber: 2))
        let n64 = try DirectFixtures.candidate(DirectFixtures.nintendoProperties(productId: 0x2019))
        XCTAssertEqual(steam.steamPlan, SteamPlan(generation: .original, receiver: false))
        XCTAssertNil(n64.steamPlan)
    }
}
