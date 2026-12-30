// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import Foundation
import XCTest

final class StreamSettingsCascadeTests: XCTestCase {

    func testThreeTierCascadeGlobalPerPcPerGameInheritanceAndDiff() {
        let global = StreamQuickSettings(
            resolution: .r1440p,
            refresh: .hz120,
            maxBitrateKbps: 50000,
            hdr: .auto,
            pacingMode: .balanced,
            codec: .av1,
            color: .yuv420,
            soundFormat: .surround51,
            displayStrategy: .virtual,
            sessionMode: .game
        )
        let pcOverride = StreamSettingsOverride(refresh: .hz144, codec: .hevc)
        let gameOverride = StreamSettingsOverride(resolution: .native, maxBitrateKbps: 0, hdr: .on)

        let resolved = StreamSettingsCascade.resolve(global: global, pc: pcOverride, app: gameOverride)
        XCTAssertEqual(resolved.resolution, .native)
        XCTAssertEqual(resolved.refresh, .hz144)
        XCTAssertEqual(resolved.maxBitrateKbps, 0, "Per-Game explicit Auto (0) overrides Global 50 Mbps")
        XCTAssertEqual(resolved.hdr, .on)
        XCTAssertEqual(resolved.codec, .hevc)
        XCTAssertEqual(resolved.soundFormat, .surround51)
        XCTAssertEqual(resolved.displayStrategy, .virtual)
        XCTAssertEqual(resolved.sessionMode, .game)

        let parent = StreamSettingsCascade.effectiveParent(global: global, pc: pcOverride)
        let roundTripDiff = StreamSettingsOverride.diff(from: parent, to: resolved)
        XCTAssertEqual(roundTripDiff, gameOverride)
        XCTAssertEqual(roundTripDiff.customizedCount, 3)
    }

    func testWirePayloadIncludesExplicitZeroBitrateNativeResolutionAndNewKnobs() {
        let settings = StreamQuickSettings(
            resolution: .native,
            refresh: .hz240,
            maxBitrateKbps: 0,
            hdr: .on,
            pacingMode: .lowestLatency,
            codec: .av1,
            color: .yuv444,
            soundFormat: .surround71,
            displayStrategy: .virtual,
            sessionMode: .desktop
        )
        let wire = settings.wirePayload(displayWidth: 3456, displayHeight: 2234)
        XCTAssertEqual(wire.maxWidth, 3456)
        XCTAssertEqual(wire.maxHeight, 2234)
        XCTAssertEqual(wire.maxFps, 240)
        XCTAssertEqual(wire.maxBitrateKbps, 0, "Zero must be explicitly emitted so Satellite resets to Auto")
        XCTAssertEqual(wire.hdr, "hdr10")
        XCTAssertEqual(StreamQuickSettings(hdr: .off).wirePayload.hdr, "sdr")
        XCTAssertEqual(StreamQuickSettings(hdr: .auto).wirePayload.hdr, "auto")
        XCTAssertEqual(wire.codec, "av1")
        XCTAssertEqual(wire.chroma, "444")
        XCTAssertEqual(wire.audioChannels, 8)
        XCTAssertEqual(wire.displayStrategy, "virtual")
        XCTAssertEqual(wire.sessionMode, "desktop")
    }

    func testLiveReconfigurePathClassifiesSatelliteAndMoonlightCorrectly() {
        let base = StreamQuickSettings()
        var bitrateOnly = base
        bitrateOnly.maxBitrateKbps = 40000
        XCTAssertEqual(StreamQuickSettings.liveReconfigurePath(from: base, to: bitrateOnly, isMoonlight: false), .fastPath1Atomic)
        XCTAssertEqual(StreamQuickSettings.liveReconfigurePath(from: base, to: bitrateOnly, isMoonlight: true), .fastPath3Reconnect)

        var resChange = base
        resChange.resolution = .r1440p
        XCTAssertEqual(StreamQuickSettings.liveReconfigurePath(from: base, to: resChange, isMoonlight: false), .fastPath2InPlace)
        XCTAssertEqual(StreamQuickSettings.liveReconfigurePath(from: base, to: resChange, isMoonlight: true), .fastPath3Reconnect)

        var hdrChange = base
        hdrChange.hdr = .on
        XCTAssertEqual(StreamQuickSettings.liveReconfigurePath(from: base, to: hdrChange, isMoonlight: false), .fastPath2InPlace)
        XCTAssertEqual(StreamQuickSettings.liveReconfigurePath(from: base, to: hdrChange, isMoonlight: true), .fastPath3Reconnect)

        var codecChange = base
        codecChange.codec = .hevc
        XCTAssertEqual(StreamQuickSettings.liveReconfigurePath(from: base, to: codecChange, isMoonlight: false), .fastPath3Reconnect)
    }

    func testMoonlightStreamConfigPreservesNativeAspectLifts120HzAndStereoCaps() {
        let serverInfo = MoonlightServerInfo(
            hostname: "Apollo",
            uniqueId: "a1",
            pairStatus: 1,
            currentGame: 0,
            state: "SUNSHINE_SERVER_FREE",
            httpsPort: 47984,
            appVersion: "7.1.431.-1",
            gfeVersion: "3.23.0.74",
            serverCodecModeSupport: MoonlightCodecSupportFlags.av1Main8
                | MoonlightCodecSupportFlags.av1Main10
                | MoonlightCodecSupportFlags.av1High10YUV444
                | MoonlightCodecSupportFlags.hevcMain10
        )
        let settings = StreamQuickSettings(
            resolution: .auto,
            refresh: .auto,
            maxBitrateKbps: 0,
            hdr: .on,
            color: .yuv444,
            soundFormat: .auto
        )
        let config = MoonlightStreamConfig.forScreenStream(
            displayWidth: 3456,
            displayHeight: 2234,
            displayRefreshHz: 240,
            displaySupportsHdr10: true,
            supportsAv1Decode: true,
            serverInfo: serverInfo,
            quickSettings: settings,
            maxAudioChannels: 6
        )
        XCTAssertEqual(config.width, 3456, "16:10 MacBook Pro aspect ratio must not be cropped to 16:9")
        XCTAssertEqual(config.height, 2234)
        XCTAssertEqual(config.fps, 240, "120 Hz hardcap must be lifted up to native 240 Hz")
        XCTAssertTrue(config.hdr10, "Explicit HDR On with HDR display enables HDR10")
        XCTAssertEqual(config.audioChannels, 6, "Auto sound selects native 5.1 output when available")
        XCTAssertTrue(config.chroma444, "4:4:4 chroma must be forwarded")
    }

    func testMoonlightResumeUrlForwardsModeAndHdrMode() {
        let launch = MoonlightLaunchRequest(
            appId: "100",
            rikey: Data(repeating: 0x11, count: 16),
            rikeyId: 1,
            hdrMode: true,
            resumeMode: "3456x2234x240"
        )
        let resumeReq = MoonlightUrls.resume(
            MoonlightEndpoint(address: "192.168.1.20"),
            uniqueId: "0123456789abcdef",
            launch: launch,
            nonce: "abcd"
        )
        XCTAssertTrue(resumeReq.pathAndQuery.contains("&mode=3456x2234x240"))
        XCTAssertTrue(resumeReq.pathAndQuery.contains("&hdrMode=1"))
    }

    func testRichScreenAppDecodesD104MetadataAndArtCatalog() throws {
        let json = """
        {
          "id": "steam:1145350",
          "kind": "game",
          "name": "Hades II",
          "sortTitle": "Hades 02",
          "running": true,
          "installed": true,
          "source": "Steam",
          "lastPlayed": 1700006400,
          "playtimeMinutes": 185,
          "sizeOnDiskBytes": 12000000000,
          "releaseYear": 2024,
          "genres": ["Action", "Roguelike"],
          "favorite": true,
          "hdrSupported": true,
          "art": {
            "cover": { "available": true, "etag": "cov-42" },
            "hero": { "available": true, "etag": "hero-9" },
            "logo": { "available": false }
          }
        }
        """
        let app = try JSONDecoder().decode(ScreenApp.self, from: Data(json.utf8))
        XCTAssertEqual(app.sortTitle, "Hades 02")
        XCTAssertEqual(app.lastPlayed, 1_700_006_400)
        XCTAssertEqual(app.playtimeMinutes, 185)
        XCTAssertEqual(app.sizeOnDiskBytes, 12_000_000_000)
        XCTAssertEqual(app.releaseYear, 2024)
        XCTAssertEqual(app.genres, ["Action", "Roguelike"])
        XCTAssertTrue(app.favorite)
        XCTAssertTrue(app.hdrSupported)
        XCTAssertTrue(app.hasArt(for: .cover))
        XCTAssertEqual(app.etag(for: .cover), "cov-42")
        XCTAssertTrue(app.hasArt(for: .hero))
        XCTAssertEqual(app.etag(for: .hero), "hero-9")
        XCTAssertFalse(app.hasArt(for: .logo))

        let isoJson = #"{"id":"celeste","kind":"game","name":"Celeste","lastPlayed":"2023-11-15T00:00:00Z"}"#
        let isoApp = try JSONDecoder().decode(ScreenApp.self, from: Data(isoJson.utf8))
        XCTAssertEqual(isoApp.lastPlayed, 1_700_006_400)
    }

    func testUnrestrictedHostCapabilityGateExcludesPyroWaveOnMacOs() {
        XCTAssertFalse(StreamHostCapabilityGate.unrestricted.supportsPyroWave)
        XCTAssertFalse(StreamHostCapabilityGate.unrestricted.supports(codec: .pyrowave))
        XCTAssertTrue(StreamHostCapabilityGate.unrestricted.supports(codec: .av1))
        XCTAssertTrue(StreamHostCapabilityGate.unrestricted.supports(codec: .hevc))
        XCTAssertTrue(StreamHostCapabilityGate.unrestricted.supports(codec: .h264))
    }
}
