// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import CoreAudio
import Darwin
import DishCore
import DishTestSupport
import XCTest
@testable import DishEngine

/// The output edge binds to a device and runs; with no pad attached, an
/// output on a transport whose clock waits on nothing else stands in,
/// rendering silence. The input edge is only ever refused here: touching a
/// microphone device asks the system for permission, which no test can
/// answer.
final class AudioUnitsTests: XCTestCase {

    /// USB, which every pad's audio function is on, the Mac's own outputs,
    /// and virtual ones such as a CI runner's Null Audio Device. Never a
    /// display's or a radio's: a DisplayPort monitor's speakers can refuse
    /// to start after the display wakes.
    private static let standInTransports: Set<UInt32> = [
        kAudioDeviceTransportTypeUSB, kAudioDeviceTransportTypeBuiltIn, kAudioDeviceTransportTypeVirtual
    ]

    private func standInOutput() -> AudioObjectID? {
        CoreAudioDeviceCatalog.devices()
            .filter { $0.outputChannels >= AudioWire.speakerChannels }
            .map(\.id)
            .first { Self.standInTransports.contains(transport(of: $0)) }
    }

    private func transport(of device: AudioObjectID) -> UInt32 {
        var property = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyTransportType,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var transport: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        let status = AudioObjectGetPropertyData(device, &property, 0, nil, &size, &transport)
        return status == noErr ? transport : 0
    }

    func testTheOutputUnitPullsTheRenderCallbackWhileRunning() async throws {
        guard let device = standInOutput() else {
            throw XCTSkip("no USB, built-in or virtual output device on this machine")
        }
        let pulls = AtomicInt(0)
        let output = try XCTUnwrap(PadAudioOutput(device: device, channels: 2) { buffer, frames in
            buffer.update(repeating: 0, count: frames * 2)
            _ = pulls.incrementAndGet()
        })
        XCTAssertTrue(output.start())
        _ = await waitUntil { pulls.get() > 0 }
        output.stop()
        XCTAssertGreaterThan(pulls.get(), 0, "the device's IO thread asked for samples")
    }

    /// As when the pad is pulled out between its route and its unit. Freed twice, the input ends the process.
    func testAnUnknownDeviceCannotBeBound() {
        XCTAssertNil(PadAudioOutput(device: AudioObjectID(0x7FFF_FFFF), channels: 2) { _, _ in })
        XCTAssertNil(PadAudioInput(device: AudioObjectID(0x7FFF_FFFF), channels: 1) { _, _ in })
    }

    /// A unit made before the refusal has no owner to dispose of it.
    func testASoundWithoutChannelsLeavesNoUnitBehind() {
        let blocks = { () -> Int in
            var heap = malloc_statistics_t()
            malloc_zone_statistics(nil, &heap)
            return Int(heap.blocks_in_use)
        }
        let before = blocks()
        for _ in 0 ..< 200 {
            XCTAssertNil(PadAudioInput(device: AudioObjectID(0x7FFF_FFFF), channels: 0) { _, _ in })
        }
        XCTAssertLessThan(blocks() - before, 200, "less than one block each")
    }

    func testTheCatalogReadsTheHALWithoutFailing() {
        for facts in CoreAudioDeviceCatalog.devices() {
            XCTAssertFalse(facts.uid.isEmpty, "every device has a UID")
        }
    }

    @MainActor
    func testTheSourceListensToTheHALWithoutFailing() {
        let source = PadAudioFunctionSource(asyncRead: CoreAudioDeviceCatalog.devices)
        source.start()
        source.stop()
        source.stop()
    }

    func testThisMacsPlayerKeepsTheChannelsOfTheSoundAndTakesItsRingFromTheDevice() {
        let device = CoreAudioOutputInfoProvider().maxOutputChannels()
        for channels in [2, 6, 8] {
            let player = ScreenAudioPlayer.onThisMac(channels: channels)
            XCTAssertEqual(player.channels, channels, "never locked to stereo")
            XCTAssertEqual(player.primaryRing.channels, device)
        }
    }

    func testTheOutputUnitKeepsItsRingForAsLongAsItLives() {
        weak var weakRing: ScreenAudioRing?
        var heldUnit: ScreenAudioOutputUnit?
        autoreleasepool {
            let ring = ScreenAudioRing(channels: 2)
            weakRing = ring
            heldUnit = ScreenAudioOutputUnit(ring: ring)
        }
        if heldUnit != nil {
            XCTAssertNotNil(weakRing, "ScreenAudioOutputUnit must strongly retain its ScreenAudioRing")
            heldUnit = nil
        }
        XCTAssertNil(weakRing, "ScreenAudioRing must deallocate once output unit is released")
    }
}
