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
        XCTAssertEqual(probe.protocolVersion, ProtocolConstants.protocolVersion)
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

    func testFullD95HostScreenAndSoundCapabilitiesDecodeAndBuildPipeline() throws {
        let probe = try JSONDecoder().decode(ServerCapabilitiesDTO.self, from: Data(Self.fullD95CapabilitiesJSON.utf8))
        XCTAssertTrue(probe.host.screenPresent)
        XCTAssertEqual(probe.host.screen.strategyConfigured, .auto)
        XCTAssertEqual(probe.host.screen.strategyActive, .virtualDriverEncode)
        XCTAssertEqual(probe.host.screen.strategies.count, 2)
        XCTAssertEqual(probe.host.screen.virtualDisplayDriver?.id, "satellite")
        XCTAssertEqual(probe.host.screen.virtualDisplayDriver?.installed, true)
        XCTAssertEqual(probe.host.screen.virtualDisplayDriver?.maxRefreshHz, 1000)
        XCTAssertEqual(probe.host.screen.hdrMode, .auto)
        XCTAssertEqual(probe.host.screen.hdr10Supported, true)
        XCTAssertEqual(probe.host.screen.matchClientMode, true)
        XCTAssertEqual(probe.host.screen.refreshMultiplier, "2x")
        XCTAssertEqual(probe.host.screen.blankPhysicalSupported, true)
        XCTAssertEqual(probe.host.screen.blankPhysicalEnabled, false)
        XCTAssertEqual(probe.host.screen.encoderName, "NVIDIA GeForce RTX 4090 (NVENC)")
        XCTAssertEqual(probe.host.screen.softwareEncoder, false)
        XCTAssertEqual(probe.host.screen.displays.first?.label, "Display 1")
        XCTAssertEqual(probe.host.sound.strategyActive, .virtualSink)
        XCTAssertEqual(probe.host.sound.periodMs, 5.0)

        let pipeline = try XCTUnwrap(probe.host.pipelineCapabilities)
        XCTAssertEqual(pipeline.strategyActive, .virtualDriverEncode)
        XCTAssertEqual(pipeline.hdr10Supported, true)
        XCTAssertEqual(pipeline.soundStrategyActive, .virtualSink)
        XCTAssertEqual(pipeline.driverInstalled, true)
        XCTAssertFalse(pipeline.softwareEncoder)
    }

    private static let fullD95CapabilitiesJSON = """
    {
      "protocolVersion": 6,
      "serverVersion": "2.7.0",
      "host": {
        "screen": {
          "supported": true,
          "available": true,
          "strategyConfigured": "auto",
          "strategyActive": "virtual_driver_encode",
          "strategies": [
            {"id": "auto", "supported": true, "available": true, "reason": null},
            {"id": "virtual_driver_encode", "supported": true, "available": true, "reason": null}
          ],
          "virtualDisplayDriver": {
            "id": "satellite",
            "installed": true,
            "version": "1.0.0.100",
            "bundledVersion": "1.0.0.100",
            "versionState": "current",
            "inDriverEncode": true,
            "maxRefreshHz": 1000
          },
          "hdrMode": "auto",
          "hdr10Supported": true,
          "matchClientMode": true,
          "refreshMultiplier": "2x",
          "blankPhysicalSupported": true,
          "blankPhysicalEnabled": false,
          "encoderName": "NVIDIA GeForce RTX 4090 (NVENC)",
          "softwareEncoder": false,
          "displays": [
            {
              "id": "disp:0a1b2c3d",
              "label": "Display 1",
              "width": 2560,
              "height": 1440,
              "refreshHz": 144,
              "hdr10": true,
              "primary": true,
              "virtual": false
            }
          ]
        },
        "sound": {
          "supported": true,
          "available": true,
          "strategyConfigured": "auto",
          "strategyActive": "virtual_sink",
          "strategies": [
            {"id": "virtual_sink", "supported": true, "available": true, "reason": null}
          ],
          "periodMs": 5.0
        }
      }
    }
    """

    func testLegacyProtocol6CapabilitiesWithoutD95FieldsYieldNilPipeline() throws {
        let json = """
        {
          "protocolVersion": 6,
          "host": {
            "screen": {"supported": true, "available": true},
            "sound": {"supported": true, "available": true}
          }
        }
        """
        let probe = try JSONDecoder().decode(ServerCapabilitiesDTO.self, from: Data(json.utf8))
        XCTAssertTrue(probe.host.screenPresent)
        XCTAssertTrue(probe.host.screen.supported)
        XCTAssertTrue(probe.host.sound.supported)
        XCTAssertNil(probe.host.pipelineCapabilities)
    }

    func testScreenViewerProbeAdvertisesHdr10OnlyWhenDisplayAndHardwareDecodeSupportIt() {
        let hwHdr = ScreenViewerProbe.supportsHdr10HardwareDecode()
        let hdrCaps = ScreenViewerProbe.supportedVideoCapabilities(refreshHz: 120, displaySupportsHdr10: true)
        let sdrCaps = ScreenViewerProbe.supportedVideoCapabilities(refreshHz: 120, displaySupportsHdr10: false)

        let hevcOnHdr = hdrCaps.first { $0.codec == .hevc }
        let h264OnHdr = hdrCaps.first { $0.codec == .h264 }
        let hevcOnSdr = sdrCaps.first { $0.codec == .hevc }

        XCTAssertEqual(hevcOnHdr?.hdr10, hwHdr)
        XCTAssertEqual(h264OnHdr?.hdr10, false)
        XCTAssertEqual(hevcOnSdr?.hdr10, false)

        let hdrDesc = ScreenViewerProbe.descriptor(
            port: 50000,
            viewerSaltHex: String(repeating: "a", count: 32),
            displayWidth: 2560,
            displayHeight: 1440,
            refreshHz: 120,
            displaySupportsHdr10: true,
            maxLuminanceNits: 1000,
            maxAudioChannels: 2
        )
        XCTAssertEqual(hdrDesc.display.hdr10, hwHdr)
        XCTAssertEqual(hdrDesc.display.maxLuminanceNits, hwHdr ? 1000 : nil)

        let sdrDesc = ScreenViewerProbe.descriptor(
            port: 50000,
            viewerSaltHex: String(repeating: "a", count: 32),
            displayWidth: 1920,
            displayHeight: 1080,
            refreshHz: 60,
            displaySupportsHdr10: false,
            maxLuminanceNits: 1000,
            maxAudioChannels: 2
        )
        XCTAssertFalse(sdrDesc.display.hdr10)
        XCTAssertNil(sdrDesc.display.maxLuminanceNits)
    }

    func testHostPowerNestingTopLevelFallbackAndD103ScreenCeilingFields() throws {
        let nested = try JSONDecoder().decode(ServerCapabilitiesDTO.self, from: Data(Self.d103HostPowerAndCeilingJSON.utf8))
        XCTAssertTrue(nested.host.powerPresent)
        XCTAssertTrue(nested.sleepSupported)
        XCTAssertTrue(nested.sleepAllowed)
        XCTAssertEqual(nested.host.screen.virtualDisplayMaxWidth, 7680)
        XCTAssertEqual(nested.host.screen.virtualDisplayMaxHeight, 4320)
        XCTAssertEqual(nested.host.screen.virtualDisplayMaxRefreshHz, 240)
        XCTAssertEqual(nested.host.screen.physicalMaxRefreshHz, 144)
        XCTAssertTrue(nested.host.screen.liveReconfigureSupported)
        XCTAssertEqual(nested.host.screen.pacingModes, ["lowest_latency", "balanced", "smooth"])

        let pipeline = try XCTUnwrap(nested.host.pipelineCapabilities)
        XCTAssertEqual(pipeline.virtualDisplayMaxWidth, 7680)
        XCTAssertEqual(pipeline.virtualDisplayMaxHeight, 4320)
        XCTAssertEqual(pipeline.virtualDisplayMaxRefreshHz, 240)
        XCTAssertEqual(pipeline.physicalMaxRefreshHz, 144)
        XCTAssertTrue(pipeline.liveReconfigureSupported)
        XCTAssertEqual(pipeline.pacingModes, ["lowest_latency", "balanced", "smooth"])

        let fallback = try JSONDecoder().decode(ServerCapabilitiesDTO.self, from: Data(Self.legacyTopLevelPowerJSON.utf8))
        XCTAssertFalse(fallback.host.powerPresent)
        XCTAssertTrue(fallback.sleepSupported)
        XCTAssertTrue(fallback.sleepAllowed)
    }

    private static let d103HostPowerAndCeilingJSON = """
    {
      "protocolVersion": 7,
      "serverVersion": "2.8.0",
      "host": {
        "power": {
          "sleepSupported": true,
          "sleepAllowed": true
        },
        "screen": {
          "supported": true,
          "available": true,
          "codecs": ["av1", "hevc", "h264"],
          "virtualDisplayMaxWidth": 7680,
          "virtualDisplayMaxHeight": 4320,
          "virtualDisplayMaxRefreshHz": 240,
          "physicalMaxRefreshHz": 144,
          "liveReconfigureSupported": true,
          "pacingModes": ["lowest_latency", "balanced", "smooth"]
        },
        "sound": {
          "supported": true,
          "available": true,
          "maxChannels": 8
        }
      }
    }
    """

    private static let legacyTopLevelPowerJSON = """
    {
      "protocolVersion": 7,
      "power": {
        "sleepSupported": true,
        "sleepAllowed": true
      }
    }
    """
}
