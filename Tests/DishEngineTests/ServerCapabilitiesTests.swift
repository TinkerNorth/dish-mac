// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import XCTest
@testable import DishEngine

/// The capabilities probe's DTO reads the contract's dynamic document and
/// treats every absent block as "not there".
final class ServerCapabilitiesTests: XCTestCase {

    func testTheFakeFixtureParses() throws {
        let json = FakeSatelliteRest.capabilitiesJSON(controllerAudio: false)
        let probe = try JSONDecoder().decode(ServerCapabilitiesDTO.self, from: Data(json.utf8))
        XCTAssertEqual(probe.protocolVersion, 6)
        XCTAssertEqual(probe.serverVersion, "1.6.0")
        XCTAssertEqual(probe.maxControllers, 16)
        XCTAssertEqual(probe.backendId, "fake")
        XCTAssertEqual(probe.backendAvailable, true)
        XCTAssertEqual(probe.capabilitiesBackendAvailable, true)
        XCTAssertTrue(probe.motionAvailable)
        XCTAssertTrue(probe.host.catalog.supported)
        XCTAssertTrue(probe.host.mouseControl.available)
        XCTAssertFalse(probe.host.keyboardControl.supported)
        XCTAssertTrue(probe.host.screenPresent)
        XCTAssertTrue(probe.host.screen.supported)
        XCTAssertTrue(probe.host.sound.supported)
        XCTAssertFalse(probe.controllerAudio.enabled)
        XCTAssertFalse(probe.reachable, "the stamp is the gateway's, not the body's")
    }

    func testTheFakeFixtureGrantsControllerAudioWhole() throws {
        let json = FakeSatelliteRest.capabilitiesJSON(controllerAudio: true)
        let probe = try JSONDecoder().decode(ServerCapabilitiesDTO.self, from: Data(json.utf8))
        XCTAssertEqual(probe.audioVerdict, HostAudioVerdict(mic: true, speaker: true, hapticAudio: true))
    }

    func testAnOlderServerOmitsBlocksAndEachReadsAbsent() throws {
        let probe = try JSONDecoder().decode(ServerCapabilitiesDTO.self, from: Data(#"{"serverVersion":"1.2.0"}"#.utf8))
        XCTAssertEqual(probe.protocolVersion, 1, "absent means a pre-versioning satellite")
        XCTAssertEqual(probe.backendId, "")
        XCTAssertNil(probe.backendAvailable)
        XCTAssertNil(probe.capabilitiesBackendAvailable, "legacy satellite without backend block reads nil")
        XCTAssertFalse(probe.motionAvailable)
        XCTAssertFalse(probe.host.catalog.supported, "no host block means an older satellite")
        XCTAssertEqual(probe.controllerAudio, ServerControllerAudio())
    }

    func testExplicitUnavailableDriverAndMacOSStubDistinguishFromLegacyAbsentBackend() throws {
        let missingDriverJSON = #"{"backend":{"id":"vigembus","supported":true,"available":false,"errorCode":"DRIVER_MISSING"}}"#
        let missingDriver = try JSONDecoder().decode(ServerCapabilitiesDTO.self, from: Data(missingDriverJSON.utf8))
        XCTAssertEqual(missingDriver.backendId, "vigembus")
        XCTAssertEqual(missingDriver.backendAvailable, false)
        XCTAssertEqual(missingDriver.capabilitiesBackendAvailable, false)

        let macStubJSON = #"{"backend":{"id":"none","supported":false,"available":false,"errorCode":null}}"#
        let macStub = try JSONDecoder().decode(ServerCapabilitiesDTO.self, from: Data(macStubJSON.utf8))
        XCTAssertEqual(macStub.backendId, "none")
        XCTAssertEqual(macStub.backendAvailable, false)
        XCTAssertEqual(macStub.capabilitiesBackendAvailable, false)

        let emptyIdJSON = #"{"backend":{"id":"","available":false}}"#
        let emptyId = try JSONDecoder().decode(ServerCapabilitiesDTO.self, from: Data(emptyIdJSON.utf8))
        XCTAssertEqual(emptyId.backendId, "")
        XCTAssertNil(emptyId.capabilitiesBackendAvailable)
    }

    func testAnEmptyBodyIsTheDefaultDocument() throws {
        let probe = try JSONDecoder().decode(ServerCapabilitiesDTO.self, from: Data("{}".utf8))
        XCTAssertEqual(probe, ServerCapabilitiesDTO())
        XCTAssertNil(probe.capabilitiesBackendAvailable)
    }

    func testAnIdentifiedBackendWithoutAnAvailabilityVerdictIsUnknown() throws {
        for document in [#"{"backend":{"id":"vigem"}}"#, #"{"backend":{"id":"none","available":null}}"#] {
            let probe = try JSONDecoder().decode(ServerCapabilitiesDTO.self, from: Data(document.utf8))
            XCTAssertNil(probe.capabilitiesBackendAvailable, document)
        }
    }

    func testAnAvailabilityVerdictWithoutABackendIdentityIsUnknown() throws {
        for document in [#"{"backend":{"available":true}}"#, #"{"backend":{"id":"","available":true}}"#] {
            let probe = try JSONDecoder().decode(ServerCapabilitiesDTO.self, from: Data(document.utf8))
            XCTAssertNil(probe.capabilitiesBackendAvailable, document)
        }
    }
}
