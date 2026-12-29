// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishEngine
import XCTest
@testable import Dish

final class PcDetailScreenMappersTests: XCTestCase {

    private let grantedAccess = ScreenAccessFacts(
        hostScreenPresent: true,
        hostScreenSupported: true,
        hostScreenAvailable: true,
        hostSoundSupported: true,
        hostSoundAvailable: true,
        screenGranted: true
    )

    private func satellitePc(protocolVersion: Int = 6, live: LinkState = .connected) -> ConnectionSummary {
        ConnectionSummary(
            id: "mid:den",
            name: "Den",
            address: "10.0.0.5",
            live: live,
            boundSlotId: nil,
            kind: .satellite,
            settledProtocolVersion: protocolVersion
        )
    }

    func testOlderSatelliteShowsNeedsSatellite26() throws {
        let screen = try XCTUnwrap(pcDetailScreenState(
            summary: satellitePc(protocolVersion: 5),
            snapshot: nil,
            remembered: nil,
            isPlayWindowOpen: false,
            heldViewerTagHex: nil
        ))
        XCTAssertEqual(screen.screenRowValue, "Needs Satellite 2.6 or later")
        XCTAssertTrue(screen.apps.isEmpty)
        XCTAssertNil(screen.showOn)
        XCTAssertNil(screen.sound)
    }

    func testScreenOffShowsWarningAndSatelliteHint() throws {
        let denied = ScreenAccessFacts(
            hostScreenPresent: true,
            hostScreenSupported: true,
            screenGranted: false,
            screenDenyReason: ProtocolConstants.hostDenyDisabledByHost
        )
        let screen = try XCTUnwrap(pcDetailScreenState(
            summary: satellitePc(),
            snapshot: PcScreenSnapshot(connectionId: "mid:den", access: denied),
            remembered: nil,
            isPlayWindowOpen: false,
            heldViewerTagHex: nil
        ))
        XCTAssertEqual(screen.screenRowValue, "Screen off on the PC")
        XCTAssertEqual(screen.screenRowHint, "Turn on “Allow screen and sound” in Satellite on the PC.")
    }

    func testUnsupportedScreenShowsScreenNotSupportedWithoutDenyReasonAndSoundAlwaysOffersWithScreen() throws {
        let unsupported = ScreenAccessFacts(
            hostScreenPresent: true,
            hostScreenSupported: false,
            hostScreenAvailable: false,
            hostSoundSupported: true,
            hostSoundAvailable: true,
            screenGranted: false,
            screenDenyReason: nil
        )
        let unsupportedScreen = try XCTUnwrap(pcDetailScreenState(
            summary: satellitePc(),
            snapshot: PcScreenSnapshot(connectionId: "mid:den", access: unsupported),
            remembered: nil,
            isPlayWindowOpen: false,
            heldViewerTagHex: nil
        ))
        XCTAssertEqual(unsupportedScreen.screenRowValue, "Screen not supported")
        XCTAssertEqual(unsupportedScreen.screenRowHint, "Open Settings in Satellite on the PC to see why.")

        let idleState = ScreenStateResponse(video: .none, audio: ScreenAudioState(on: .none, route: .picture))
        let idleScreen = try XCTUnwrap(pcDetailScreenState(
            summary: satellitePc(),
            snapshot: PcScreenSnapshot(connectionId: "mid:den", access: grantedAccess, state: idleState),
            remembered: nil,
            isPlayWindowOpen: false,
            heldViewerTagHex: nil
        ))
        XCTAssertEqual(idleScreen.sound?.showsWithScreen, true, "With the screen must always be offered")
    }

    func testRunningNonDesktopAppCloseConfirmationWarnsWhenCurrentApp() throws {
        let state = ScreenStateResponse(
            apps: [
                ScreenApp(id: "desktop", kind: .desktop, name: "Desktop", running: true, closing: false),
                ScreenApp(id: "steam-bp", kind: .steamBigPicture, name: "Steam Big Picture", running: true, closing: false),
                ScreenApp(id: "playnite", kind: .playnite, name: "Playnite", running: true, closing: false)
            ],
            app: ScreenCurrentApp(id: "steam-bp", state: .running),
            video: .cast(target: "cast:tv1", name: "Living room TV", sentBy: .selfDevice)
        )
        let snap = PcScreenSnapshot(
            connectionId: "mid:den",
            access: grantedAccess,
            state: state,
            targets: [ScreenTarget(id: "cast:tv1", kind: "cast", name: "Living room TV")],
            targetsSearching: false
        )
        let screen = try XCTUnwrap(pcDetailScreenState(
            summary: satellitePc(),
            snapshot: snap,
            remembered: nil,
            isPlayWindowOpen: false,
            heldViewerTagHex: nil
        ))
        XCTAssertEqual(screen.screenRowValue, "Allowed")
        XCTAssertEqual(screen.screenRowSubline, "On Living room TV")
        XCTAssertFalse(screen.apps[0].canClose, "Desktop is never closeable")
        XCTAssertTrue(screen.apps[1].canClose)
        XCTAssertTrue(screen.apps[1].isSelected)
        XCTAssertEqual(screen.apps[1].closeConfirm.confirm, "Close app")
        XCTAssertTrue(screen.apps[1].closeConfirm.message.contains("The picture stops on every device when it has closed."))
        XCTAssertTrue(screen.apps[2].canClose)
        XCTAssertFalse(screen.apps[2].closeConfirm.message.contains("The picture stops on every device when it has closed."))
        XCTAssertEqual(screen.showOn?.currentChoice, PcDetailShowOnChoice.cast(id: "cast:tv1", name: "Living room TV"))
        XCTAssertEqual(screen.showOn?.targets.count, 1)
    }

    func testCastDisconnectAndForgetCopyRespectSentBySelf() {
        let selfCast = PcScreenSnapshot(
            connectionId: "mid:den",
            access: grantedAccess,
            state: ScreenStateResponse(video: .cast(target: "cast:tv1", name: "Living room TV", sentBy: .selfDevice))
        )
        let otherCast = PcScreenSnapshot(
            connectionId: "mid:den",
            access: grantedAccess,
            state: ScreenStateResponse(video: .cast(target: "cast:tv1", name: "Living room TV", sentBy: .other))
        )
        XCTAssertEqual(pcDetailCastDisconnectNote(snapshot: selfCast), "The screen stays on Living room TV.")
        XCTAssertEqual(pcDetailCastDisconnectNote(snapshot: otherCast), "The screen stays on Living room TV.")
        XCTAssertEqual(pcDetailCastForgetSuffix(snapshot: selfCast), "Also stops the screen on Living room TV.")
        XCTAssertNil(pcDetailCastForgetSuffix(snapshot: otherCast))
    }

    func testPictureFiguresFormatting() {
        let withLatency = ScreenMediaTelemetry(width: 1920, height: 1080, fps: 60, latencyMs: 14)
        XCTAssertEqual(screenPictureFiguresText(withLatency), "1920 × 1080 · 60 fps · 14 ms")
        let withoutLatency = ScreenMediaTelemetry(width: 2560, height: 1440, fps: 120, latencyMs: nil)
        XCTAssertEqual(screenPictureFiguresText(withoutLatency), "2560 × 1440 · 120 fps")
        XCTAssertNil(screenPictureFiguresText(ScreenMediaTelemetry()))
    }

    func testHostPipelineRowFormatsVirtualDisplayHdr10VirtualSound() throws {
        var access = grantedAccess
        access.hostPipeline = HostPipelineCapabilities(
            strategyConfigured: .auto,
            strategyActive: .virtualDriverEncode,
            hdrMode: .auto,
            hdr10Supported: true,
            encoderName: "NVIDIA NVENC",
            softwareEncoder: false,
            soundStrategyConfigured: .auto,
            soundStrategyActive: .virtualSink
        )
        let screen = try XCTUnwrap(pcDetailScreenState(
            summary: satellitePc(),
            snapshot: PcScreenSnapshot(connectionId: "mid:den", access: access),
            remembered: nil,
            isPlayWindowOpen: false,
            heldViewerTagHex: nil
        ))
        let row = try XCTUnwrap(screen.hostPipeline)
        XCTAssertEqual(row.label, "Host pipeline")
        XCTAssertEqual(row.value, "Virtual display · HDR10 · Virtual sound")
        XCTAssertNil(row.softwareEncodingNote)
    }

    func testHostPipelineRowFormatsPhysicalMonitorSdrSharedSpeakersAndSoftwareNote() throws {
        var access = grantedAccess
        access.hostPipeline = HostPipelineCapabilities(
            strategyActive: .physicalMirror,
            hdrMode: .sdr,
            hdr10Supported: false,
            softwareEncoder: true,
            soundStrategyActive: .loopbackShared
        )
        let screen = try XCTUnwrap(pcDetailScreenState(
            summary: satellitePc(),
            snapshot: PcScreenSnapshot(connectionId: "mid:den", access: access),
            remembered: nil,
            isPlayWindowOpen: false,
            heldViewerTagHex: nil
        ))
        let row = try XCTUnwrap(screen.hostPipeline)
        XCTAssertEqual(row.label, "Host pipeline")
        XCTAssertEqual(row.value, "Physical monitor · SDR · Shared speakers")
        XCTAssertEqual(row.softwareEncodingNote, "Using software encoding on the PC.")
    }

    func testHostPipelineRowPrefersLiveStreamTelemetryOverCapabilities() throws {
        var access = grantedAccess
        access.hostPipeline = HostPipelineCapabilities(
            strategyActive: .physicalMirror,
            hdrMode: .sdr,
            hdr10Supported: false,
            softwareEncoder: false,
            soundStrategyActive: .loopbackShared
        )
        let liveOffer = ScreenStreamOffer(
            id: 7,
            port: 9880,
            salt: "00112233445566778899aabbccddeeff",
            viewerTag: "1e79070dc43a730d",
            aead: .aes256gcm,
            video: ScreenVideoStreamSpec(codec: .hevc, width: 2560, height: 1440, fps: 120, hdr: .hdr10, displayMode: .virtualCapture),
            audio: ScreenAudioStreamSpec(soundStrategy: .virtualSink),
            telemetry: ScreenStreamTelemetryDto(
                hdr: .hdr10,
                displayMode: .virtualCapture,
                strategyActive: .virtualCapture,
                soundStrategyActive: .virtualSink,
                softwareEncoder: true
            )
        )
        let state = ScreenStateResponse(video: .selfDevice, stream: liveOffer)
        let screen = try XCTUnwrap(pcDetailScreenState(
            summary: satellitePc(),
            snapshot: PcScreenSnapshot(connectionId: "mid:den", access: access, state: state),
            remembered: nil,
            isPlayWindowOpen: true,
            heldViewerTagHex: "1e79070dc43a730d"
        ))
        let row = try XCTUnwrap(screen.hostPipeline)
        XCTAssertEqual(row.value, "Virtual display · HDR10 · Virtual sound")
        XCTAssertEqual(row.softwareEncodingNote, "Using software encoding on the PC.")
    }

    func testHostPipelineRowOmittedForLegacyProtocol6AndSupportsSoftwareOnlyFallback() throws {
        let legacyScreen = try XCTUnwrap(pcDetailScreenState(
            summary: satellitePc(),
            snapshot: PcScreenSnapshot(connectionId: "mid:den", access: grantedAccess),
            remembered: nil,
            isPlayWindowOpen: false,
            heldViewerTagHex: nil
        ))
        XCTAssertNil(legacyScreen.hostPipeline, "older Protocol 6 Satellite omits Host pipeline cleanly")

        var swOnlyAccess = grantedAccess
        swOnlyAccess.hostPipeline = HostPipelineCapabilities(softwareEncoder: true)
        let swOnlyScreen = try XCTUnwrap(pcDetailScreenState(
            summary: satellitePc(),
            snapshot: PcScreenSnapshot(connectionId: "mid:den", access: swOnlyAccess),
            remembered: nil,
            isPlayWindowOpen: false,
            heldViewerTagHex: nil
        ))
        let swRow = try XCTUnwrap(swOnlyScreen.hostPipeline)
        XCTAssertEqual(swRow.value, "Software encoding")
        XCTAssertEqual(swRow.softwareEncodingNote, "Using software encoding on the PC.")
    }

    func testPcDetailCloseAppShowsMultiViewerWarningWhenMultipleViewersWatch() throws {
        let state = ScreenStateResponse(
            apps: [ScreenApp(id: "hades", kind: .game, name: "Hades II", running: true)],
            app: ScreenCurrentApp(id: "hades", state: .running),
            video: .selfDevice,
            multiStream: MultiStreamMetaDto(enabled: true, activeStreamCount: 3, activeViewerCount: 3)
        )
        let screen = try XCTUnwrap(pcDetailScreenState(
            summary: satellitePc(),
            snapshot: PcScreenSnapshot(connectionId: "mid:den", access: grantedAccess, state: state),
            remembered: nil,
            isPlayWindowOpen: true,
            heldViewerTagHex: nil
        ))
        let appRow = try XCTUnwrap(screen.apps.first { $0.id == "hades" })
        XCTAssertEqual(appRow.closeConfirm.message, "Closes Hades II for all 3 viewers. Unsaved progress may be lost.")
    }
}
