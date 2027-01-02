// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import Foundation
import XCTest

/// Wire encoding/decoding round-trips and legacy-field fallback tests for
/// Protocol 8 `MultiStreamModels` and `MultiStreamSessionModels`.
final class MultiStreamModelsTests: XCTestCase {

    func testInputControlModeCycleAudioRouteAndCallerRole() {
        XCTAssertEqual(StreamInputControlMode.viewOnly.nextCycle, .gamepadOnly)
        XCTAssertEqual(StreamInputControlMode.gamepadOnly.nextCycle, .interactive)
        XCTAssertEqual(StreamInputControlMode.interactive.nextCycle, .viewOnly)

        XCTAssertEqual(MultiStreamAudioRoute.fromLegacy(.picture), .withStream)
        XCTAssertEqual(MultiStreamAudioRoute.fromLegacy(.device), .deviceOnly)
        XCTAssertEqual(MultiStreamAudioRoute.fromLegacy(.off), .off)

        XCTAssertEqual(MultiStreamCallerRole(wireName: "admin"), .admin)
        XCTAssertEqual(MultiStreamCallerRole(wireName: "guest"), .guest)
        XCTAssertEqual(MultiStreamCallerRole(wireName: nil), .guest)
        XCTAssertEqual(MultiStreamCallerRole(wireName: "unknown"), .guest)
    }

    func testSessionSummaryAndStreamsResponseDecodeDefaultsAndPayloads() throws {
        let empty = Data("{}".utf8)
        XCTAssertEqual(try JSONDecoder().decode(MultiStreamSessionAppDto.self, from: empty), MultiStreamSessionAppDto())

        let summaryDefault = try JSONDecoder().decode(MultiStreamSessionSummaryDto.self, from: empty)
        XCTAssertEqual(summaryDefault.id, "")
        XCTAssertTrue(summaryDefault.joinable)
        XCTAssertEqual(summaryDefault.displayKind, "physical")

        let streamsJson = Data(
            """
            {
              "epoch": 7,
              "callerRole": "admin",
              "panicMutedGuests": true,
              "streams": [{
                "streamId": 42, "displaySourceId": "v1", "displayKind": "virtual",
                "isSelf": true, "ownerRole": "admin", "inputPolicy": "interactive",
                "video": {"width": 1920, "height": 1080, "fps": 120, "codec": "hevc"}
              }],
              "displays": [{"id": "v1", "kind": "virtual", "label": "Virtual 1", "primary": false, "attachCount": 2}],
              "sessions": [{
                "displayId": "v1", "displayLabel": "Virtual 1", "displayKind": "virtual",
                "activeApp": {"id": "a1", "name": "Hades", "state": "running"},
                "viewerCount": 2, "joinable": true, "isOwn": true, "hasAudio": true,
                "includesCast": true, "castTargetName": "TV"
              }]
            }
            """.utf8
        )
        let response = try JSONDecoder().decode(MultiStreamStreamsResponse.self, from: streamsJson)
        XCTAssertEqual(response.epoch, 7)
        XCTAssertEqual(response.callerRole, .admin)
        XCTAssertTrue(response.panicMutedGuests)
        XCTAssertEqual(response.streams.first?.id, 42)
        XCTAssertEqual(response.streams.first?.width, 1920)
        XCTAssertEqual(response.sessions.first?.id, "v1")
        XCTAssertEqual(response.sessions.first?.activeApp?.name, "Hades")

        let defaultResp = try JSONDecoder().decode(MultiStreamStreamsResponse.self, from: empty)
        XCTAssertEqual(defaultResp, MultiStreamStreamsResponse())
    }

    func testDisplayDriverAndCapacityRoundTrips() throws {
        let cap = MultiStreamCapacityDto(maxStreams: 4, maxVirtualDisplays: 2, encoderSlotsMax: 3)
        XCTAssertEqual(cap.maxVirtualDisplays, 2)

        let display = MultiStreamDisplayDto(
            id: "d1",
            name: "Main",
            isVirtual: false,
            isPrimary: true,
            width: 2560,
            height: 1440,
            refreshHz: 144,
            hdr10: true,
            activeStreamCount: 1
        )
        let decodedDisplay = try JSONDecoder().decode(MultiStreamDisplayDto.self, from: JSONEncoder().encode(display))
        XCTAssertEqual(decodedDisplay, display)
        let legacyDisplay = try JSONDecoder().decode(
            MultiStreamDisplayDto.self,
            from: Data(#"{"id":"d2","name":"Legacy","isVirtual":true,"isPrimary":true,"activeStreamCount":3}"#.utf8)
        )
        XCTAssertEqual(legacyDisplay.name, "Legacy")
        XCTAssertTrue(legacyDisplay.isVirtual)
        XCTAssertEqual(legacyDisplay.activeStreamCount, 3)

        let driver = MultiStreamVirtualDisplayDriverDto(
            driverId: "idd",
            available: true,
            version: "1.2",
            bundledVersion: "1.2",
            versionState: "current",
            inDriverEncode: true,
            maxRefreshHz: 120,
            maxDisplays: 4
        )
        XCTAssertEqual(try JSONDecoder().decode(MultiStreamVirtualDisplayDriverDto.self, from: JSONEncoder().encode(driver)), driver)
        let legacyDriver = try JSONDecoder().decode(
            MultiStreamVirtualDisplayDriverDto.self,
            from: Data(#"{"driverId":"old","available":true}"#.utf8)
        )
        XCTAssertEqual(legacyDriver.driverId, "old")
        XCTAssertTrue(legacyDriver.available)
    }

    func testEntryMetaAndDisplaysResponseRoundTrips() throws {
        let display = MultiStreamDisplayDto(id: "d1", name: "Main", isPrimary: true)
        let entry = MultiStreamEntryDto(
            id: 9,
            displayId: "d1",
            displayName: "Main",
            isVirtualDisplay: true,
            isSelf: true,
            isAdmin: true,
            deviceId: "dev1",
            deviceName: "Mac",
            inputMode: .gamepadOnly,
            degradationReason: "bandwidth"
        )
        let roundTrippedEntry = try JSONDecoder().decode(MultiStreamEntryDto.self, from: JSONEncoder().encode(entry))
        XCTAssertEqual(roundTrippedEntry.id, 9)
        XCTAssertEqual(roundTrippedEntry.inputMode, .gamepadOnly)
        XCTAssertTrue(roundTrippedEntry.isVirtualDisplay)
        XCTAssertTrue(roundTrippedEntry.isAdmin)

        let meta = MultiStreamMetaDto(
            enabled: true,
            callerRole: .admin,
            maxStreams: 4,
            maxCastLanes: 2,
            maxVirtualDisplays: 2,
            activeVirtualDisplays: 1,
            panicMuteActive: true,
            streams: [entry],
            displays: [display]
        )
        let roundTrippedMeta = try JSONDecoder().decode(MultiStreamMetaDto.self, from: JSONEncoder().encode(meta))
        XCTAssertTrue(roundTrippedMeta.enabled)
        XCTAssertTrue(roundTrippedMeta.panicMuteActive)
        XCTAssertEqual(roundTrippedMeta.streams.count, 1)

        let displaysResp = try JSONDecoder().decode(MultiStreamDisplaysResponse.self, from: Data("{}".utf8))
        XCTAssertEqual(displaysResp, MultiStreamDisplaysResponse())
    }
}
