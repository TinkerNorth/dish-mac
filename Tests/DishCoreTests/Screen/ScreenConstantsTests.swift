// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import XCTest

/// Exhaustive wire flag, channel encoding, and end-reason round-trip tests
/// for `ScreenConstants`.
final class ScreenConstantsTests: XCTestCase {

    func testAudioFlagsChannelEncodingAndDecoding() {
        XCTAssertEqual(ScreenAudioFlags.channelFlag(for: 2), .channelStereo)
        XCTAssertEqual(ScreenAudioFlags.channelFlag(for: 6), .channel51)
        XCTAssertEqual(ScreenAudioFlags.channelFlag(for: 8), .channel71)
        XCTAssertEqual(ScreenAudioFlags.channelFlag(for: 4), [])

        XCTAssertEqual(ScreenAudioFlags.channelStereo.declaredChannels, 2)
        XCTAssertEqual(ScreenAudioFlags.channel51.declaredChannels, 6)
        XCTAssertEqual(ScreenAudioFlags.channel71.declaredChannels, 8)
        XCTAssertNil(ScreenAudioFlags([]).declaredChannels)
        XCTAssertEqual(ScreenAudioFlags([.redundant, .pcm16, .channel51]).declaredChannels, 6)
    }

    func testScreenEndReasonWireNameAndCodeRoundTripsAllCases() {
        for reason in ScreenEndReason.allCases {
            XCTAssertEqual(ScreenEndReason(wireCode: reason.rawValue), reason)
            XCTAssertEqual(ScreenEndReason(wireName: reason.wireName), reason)
        }
        XCTAssertEqual(ScreenEndReason(wireCode: 0), .stopped)
        XCTAssertEqual(ScreenEndReason(wireCode: 255), .stopped)
        XCTAssertEqual(ScreenEndReason(wireName: "unknown_future_reason"), .stopped)
    }
}
