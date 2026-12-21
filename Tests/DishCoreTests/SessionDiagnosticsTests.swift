// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import XCTest
@testable import DishCore

/// Every answer the ack gives has an Unknown, because a session is live
/// before its first enriched ack.
final class SessionDiagnosticsTests: XCTestCase {

    func testTheEpochAgreesOnlyWhenTheHostSaysWhatWeApplied() {
        XCTAssertEqual(epochAgreement(hostEpoch: nil, appliedEpoch: 3), .unknown)
        XCTAssertEqual(epochAgreement(hostEpoch: 3, appliedEpoch: 3), .inStep)
        XCTAssertEqual(epochAgreement(hostEpoch: 4, appliedEpoch: 3), .diverged)
    }

    func testTheBitmapAgreesOnlyWhenItMatchesTheConfirmedSet() {
        XCTAssertEqual(bitmapAgreement(hostBitmap: nil, confirmedBitmap: 0b1), .unknown)
        XCTAssertEqual(bitmapAgreement(hostBitmap: 0b1, confirmedBitmap: 0b1), .inStep)
        XCTAssertEqual(bitmapAgreement(hostBitmap: 0b11, confirmedBitmap: 0b1), .diverged)
    }

    func testTheBitmapNamesItsIndicesLowestFirstAndInsideSixteen() {
        XCTAssertEqual(bitmapIndices(0), [])
        XCTAssertEqual(bitmapIndices(0b1000_0000_0000_0101), [0, 2, 15])
        XCTAssertTrue(bitmapHasIndex(0b100, 2))
        XCTAssertFalse(bitmapHasIndex(0b100, 1))
        XCTAssertFalse(bitmapHasIndex(0xFFFF, 16), "past the wire's width is never set")
        XCTAssertFalse(bitmapHasIndex(0xFFFF, -1))
    }

    func testStreamingReadsTheIndexOutOfTheHostsBitmap() {
        XCTAssertEqual(streamingOf(hostBitmap: nil, controllerIndex: 0), .unknown)
        XCTAssertEqual(streamingOf(hostBitmap: 0b1, controllerIndex: 0), .yes)
        XCTAssertEqual(streamingOf(hostBitmap: 0b1, controllerIndex: 1), .no)
    }

    func testHostBackendTruthTableCoversIdleActiveMissingStubCrashLegacyAndPreAck() {
        struct Row {
            let label: String
            let cap: Bool?
            let ack: Bool?
            let active: Int?
            let backend: HostBackend
            let unavailable: Bool
        }
        let rows: [Row] = [
            // Healthy idle (Satellite lazily closes bus at 0 active controllers)
            Row(label: "healthy idle", cap: true, ack: false, active: 0, backend: .idle, unavailable: false),
            // Healthy active
            Row(label: "healthy active", cap: true, ack: true, active: 1, backend: .available, unavailable: false),
            Row(label: "healthy bus open zero count", cap: true, ack: true, active: 0, backend: .available, unavailable: false),
            // Missing driver (Windows/Linux: id non-empty, available: false)
            Row(label: "missing driver idle ack", cap: false, ack: false, active: 0, backend: .unavailable, unavailable: true),
            Row(label: "missing driver pre-ack", cap: false, ack: nil, active: nil, backend: .unavailable, unavailable: true),
            Row(label: "missing driver overrides ack true", cap: false, ack: true, active: 1, backend: .unavailable, unavailable: true),
            // macOS stub ("none", available: false)
            Row(label: "macOS stub idle ack", cap: false, ack: false, active: 0, backend: .unavailable, unavailable: true),
            // Live bus crash (probe healthy, bus closes while controller active)
            Row(label: "live bus crash", cap: true, ack: false, active: 1, backend: .unavailable, unavailable: true),
            Row(label: "legacy live bus crash", cap: nil, ack: false, active: 2, backend: .unavailable, unavailable: true),
            // Legacy Satellite (absent backend block -> capabilitiesBackendAvailable == nil)
            Row(label: "legacy idle", cap: nil, ack: false, active: 0, backend: .idle, unavailable: false),
            Row(label: "legacy active", cap: nil, ack: true, active: 1, backend: .available, unavailable: false),
            Row(label: "legacy pre-ack", cap: nil, ack: nil, active: nil, backend: .unknown, unavailable: false),
            // Pre-ack on healthy host
            Row(label: "healthy pre-ack", cap: true, ack: nil, active: nil, backend: .unknown, unavailable: false),
            // Edge cases
            Row(label: "ack false nil count", cap: nil, ack: false, active: nil, backend: .idle, unavailable: false),
            Row(label: "ack nil nonzero count", cap: nil, ack: nil, active: 1, backend: .unknown, unavailable: false)
        ]
        for row in rows {
            XCTAssertEqual(
                hostBackendOf(
                    ackBackendAvailable: row.ack,
                    activeControllers: row.active,
                    capabilitiesBackendAvailable: row.cap
                ),
                row.backend,
                row.label
            )
            XCTAssertEqual(
                isSatelliteBackendUnavailable(
                    capabilitiesBackendAvailable: row.cap,
                    ackBackendAvailable: row.ack,
                    ackActiveControllers: row.active
                ),
                row.unavailable,
                row.label
            )
        }
    }

    func testTheAdvertisedCapsComeBackInWireBitOrder() {
        XCTAssertEqual(advertisedCaps(0), [])
        let word = ProtocolConstants.capRumble | ProtocolConstants.capMotion | ProtocolConstants.capPlayerLeds | ProtocolConstants
            .capHapticAudio | ProtocolConstants.capExtendedButtons
        XCTAssertEqual(advertisedCaps(word), [.rumble, .motion, .playerLeds, .hapticAudio, .extendedButtons])
        XCTAssertEqual(advertisedCaps(0xFFFF), WireCap.allCases, "every bit the wire names, nothing else")
    }

    func testEveryWireCapHasItsOwnBit() {
        let bits = WireCap.allCases.map(wireCapBit)
        XCTAssertEqual(Set(bits).count, bits.count)
        XCTAssertEqual(bits, bits.sorted(), "declaration order is wire-bit order")
    }
}
