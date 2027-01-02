// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import Foundation
import XCTest

/// Round-trip wire encoding/decoding and lenient unknown-value handling for
/// D-95 host display/sound strategy models and capabilities DTOs.
final class HostPipelineModelsTests: XCTestCase {

    func testDisplaySoundHdrDynamicRangeAndColorSpaceWireRoundTrips() throws {
        let displayCases: [(ScreenDisplayStrategy, String, Bool)] = [
            (.auto, "auto", false),
            (.virtualDriverEncode, "virtual_driver_encode", true),
            (.virtualCapture, "virtual_capture", true),
            (.physicalMirror, "physical_mirror", false),
            (.unknown("future_mode"), "future_mode", false)
        ]
        for (value, wire, expectedVirtual) in displayCases {
            XCTAssertEqual(value.wireName, wire)
            XCTAssertEqual(ScreenDisplayStrategy(wireName: wire), value)
            XCTAssertEqual(value.isVirtual, expectedVirtual)
            let encoded = try JSONEncoder().encode(value)
            XCTAssertEqual(try JSONDecoder().decode(ScreenDisplayStrategy.self, from: encoded), value)
        }
        XCTAssertEqual(try JSONDecoder().decode(ScreenDisplayStrategy.self, from: Data("123".utf8)), .unknown(""))

        for (value, wire) in [
            (ScreenSoundStrategy.auto, "auto"), (.virtualSink, "virtual_sink"),
            (.loopbackShared, "loopback_shared"), (.unknown("pipewire"), "pipewire")
        ] {
            XCTAssertEqual(value.wireName, wire)
            XCTAssertEqual(ScreenSoundStrategy(wireName: wire), value)
            let encoded = try JSONEncoder().encode(value)
            XCTAssertEqual(try JSONDecoder().decode(ScreenSoundStrategy.self, from: encoded), value)
        }
        XCTAssertEqual(try JSONDecoder().decode(ScreenSoundStrategy.self, from: Data("null".utf8)), .unknown(""))

        for (value, wire) in [(ScreenHdrMode.auto, "auto"), (.sdr, "sdr"), (.hdr10, "hdr10"), (.unknown("dv"), "dv")] {
            XCTAssertEqual(value.wireName, wire)
            XCTAssertEqual(ScreenHdrMode(wireName: wire), value)
            let encoded = try JSONEncoder().encode(value)
            XCTAssertEqual(try JSONDecoder().decode(ScreenHdrMode.self, from: encoded), value)
        }
        XCTAssertEqual(try JSONDecoder().decode(ScreenHdrMode.self, from: Data("false".utf8)), .unknown(""))
    }

    func testDynamicRangeAndColorSpaceWireRoundTrips() throws {
        for (value, wire) in [(ScreenDynamicRange.sdr, "sdr"), (.hdr10, "hdr10"), (.unknown("hlg"), "hlg")] {
            XCTAssertEqual(value.wireName, wire)
            XCTAssertEqual(ScreenDynamicRange(wireName: wire), value)
            let encoded = try JSONEncoder().encode(value)
            XCTAssertEqual(try JSONDecoder().decode(ScreenDynamicRange.self, from: encoded), value)
        }
        XCTAssertEqual(try JSONDecoder().decode(ScreenDynamicRange.self, from: Data("0".utf8)), .unknown(""))

        for (value, wire) in [(ScreenColorSpace.bt709, "bt709"), (.bt2020pq, "bt2020pq"), (.unknown("p3"), "p3")] {
            XCTAssertEqual(value.wireName, wire)
            XCTAssertEqual(ScreenColorSpace(wireName: wire), value)
            let encoded = try JSONEncoder().encode(value)
            XCTAssertEqual(try JSONDecoder().decode(ScreenColorSpace.self, from: encoded), value)
        }
        XCTAssertEqual(try JSONDecoder().decode(ScreenColorSpace.self, from: Data("0".utf8)), .unknown(""))
    }

    func testHostStrategyVirtualDriverAndDisplayInfoDecodeDefaultsAndFullPayloads() throws {
        let empty = Data("{}".utf8)
        let optDefault = try JSONDecoder().decode(HostStrategyOption.self, from: empty)
        XCTAssertEqual(optDefault, HostStrategyOption(id: "", supported: false, available: false, reason: nil))
        let optEmptyReason = try JSONDecoder().decode(
            HostStrategyOption.self,
            from: Data(#"{"id":"virtual","supported":true,"available":false,"reason":""}"#.utf8)
        )
        XCTAssertNil(optEmptyReason.reason)
        let optWithReason = try JSONDecoder().decode(
            HostStrategyOption.self,
            from: Data(#"{"id":"virtual","supported":true,"available":false,"reason":"driver_missing"}"#.utf8)
        )
        XCTAssertEqual(optWithReason.reason, "driver_missing")

        let drvDefault = try JSONDecoder().decode(HostVirtualDisplayDriver.self, from: empty)
        XCTAssertEqual(drvDefault, HostVirtualDisplayDriver())
        let drvJson = #"{"id":"dish_idd","installed":true,"version":"2.0","bundledVersion":"2.0","#
            + #""versionState":"current","inDriverEncode":true,"maxRefreshHz":240}"#
        let drvFull = try JSONDecoder().decode(HostVirtualDisplayDriver.self, from: Data(drvJson.utf8))
        XCTAssertTrue(drvFull.installed)
        XCTAssertTrue(drvFull.inDriverEncode)
        XCTAssertEqual(drvFull.maxRefreshHz, 240)

        let dispDefault = try JSONDecoder().decode(HostDisplayInfo.self, from: empty)
        XCTAssertEqual(dispDefault, HostDisplayInfo())
        let dispFull = try JSONDecoder().decode(
            HostDisplayInfo.self,
            from: Data(
                #"{"id":"d1","label":"Main","width":3840,"height":2160,"refreshHz":120,"hdr10":true,"primary":true,"virtual":true}"#.utf8
            )
        )
        XCTAssertEqual(dispFull.width, 3840)
        XCTAssertTrue(dispFull.hdr10)
        XCTAssertTrue(dispFull.primary)
        XCTAssertTrue(dispFull.isVirtual)
    }
}
