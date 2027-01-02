// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishEngine
import SwiftUI
import XCTest
@testable import Dish

/// PC detail (D-66, D-70, D-75): unified Satellite + Moonlight surface,
/// dynamic 16-slot capacity and private `otherSlots` ("elsewhere"),
/// Protocol v5 mouse-control deny reasons (`disabledByHost` vs `notSupported`),
/// TOFU fingerprint, and Forget confirmation naming bound controllers.
final class PcDetailMappersTests: XCTestCase {

    func testMissingConnectionShowsEmptyState() {
        let state = pcDetailPageState(
            PcDetailInputs(connectionId: "gone", connections: [], slots: [], connectionsFacts: ConnectionsFacts()),
            words: .app
        )
        XCTAssertEqual(state, .missing(title: L10n.app.noPcsYet, message: L10n.app.installSatelliteOrAddMoonlight))
    }

    func testSatelliteSixteenSlotsElsewhereMouseDeniedAndForgetConfirm() {
        let ds = PickableType(id: 2, slug: "dualsense", name: "DualSense", shortName: "DualSense", description: "")
        let pad1 = ControllerSlot(
            id: "pad-1",
            name: "DualSense",
            boundConnectionId: "pc-1",
            emulation: SlotEmulation(type: 2, isOverride: false, offered: [ds]),
            family: .dualSense
        )
        let pc = ConnectionSummary(
            id: "pc-1",
            name: "Living Room PC",
            address: "192.0.2.20",
            live: .connected,
            boundSlotId: "pad-1",
            compat: .current,
            kind: .satellite,
            boundSlotIds: ["pad-1"],
            maxControllers: 16,
            otherSlots: 2,
            mouseControlGranted: false,
            mouseControlDenyReason: ProtocolConstants.hostDenyDisabledByHost,
            hapticAudioAvailable: true,
            tofuFingerprint: "AB:CD:EF:01"
        )

        let state = pcDetailPageState(
            PcDetailInputs(connectionId: "pc-1", connections: [pc], slots: [pad1], connectionsFacts: ConnectionsFacts()),
            words: .app
        )
        guard case let .loaded(detail) = state else {
            return XCTFail("expected loaded PC detail, got \(state)")
        }
        XCTAssertEqual(detail.maxSlots, 16)
        XCTAssertEqual(detail.yoursSlots, 1)
        XCTAssertEqual(detail.elsewhereSlots, 2)
        XCTAssertEqual(detail.fingerprintValue, "AB:CD:EF:01")
        XCTAssertEqual(detail.capabilities.mouseControlValue, L10n.app.disabledOnPc)
        XCTAssertEqual(detail.capabilities.hapticAudioValue, L10n.app.allowed)
        XCTAssertEqual(detail.boundPads.count, 1)
        XCTAssertEqual(detail.boundPads.first?.slotText, L10n.app.slotNOfN(1, 16))
        XCTAssertTrue(detail.forgetConfirm.message.contains("DualSense"))
    }

    func testMouseControlNotSupportedIsDistinctFromDisabledByHost() {
        let pc = ConnectionSummary(
            id: "pc-1",
            name: "Linux Box",
            live: .connected,
            boundSlotId: nil,
            mouseControlGranted: false,
            mouseControlDenyReason: ProtocolConstants.hostDenyNotSupported
        )
        let state = pcDetailPageState(
            PcDetailInputs(connectionId: "pc-1", connections: [pc], slots: [], connectionsFacts: ConnectionsFacts()),
            words: .app
        )
        guard case let .loaded(detail) = state else {
            return XCTFail("expected loaded PC detail")
        }
        XCTAssertEqual(detail.capabilities.mouseControlValue, L10n.app.notSupported)
        let card = homePcCardModel(pc, slots: [], pairingInFlight: false, words: .app)
        XCTAssertEqual(card.visual.sessionValue, L10n.app.mouseControlNotSupported)
    }

    func testMoonlightDetailIncludesAppPickerAndFourSlotMax() throws {
        let host = ConnectionSummary(
            id: "ml-1",
            name: "Gaming PC",
            address: "192.0.2.30",
            live: .ready,
            boundSlotId: nil,
            kind: .moonlight
        )
        var facts = ConnectionsFacts()
        facts.moonlight.apps = ["ml-1": [MoonlightApp(id: "101", title: "Desktop", hdrSupported: false)]]
        facts.moonlight.pickedApps = ["ml-1": "101"]

        let state = pcDetailPageState(
            PcDetailInputs(connectionId: "ml-1", connections: [host], slots: [], connectionsFacts: facts),
            words: .app
        )
        guard case let .loaded(detail) = state else {
            return XCTFail("expected loaded Moonlight PC detail")
        }
        XCTAssertTrue(detail.isMoonlight)
        XCTAssertEqual(detail.maxSlots, 4)
        let picker = try XCTUnwrap(detail.appPicker)
        XCTAssertEqual(picker.selection, "101")
        XCTAssertEqual(picker.options.map(\.title), ["Desktop"])
    }

    func testMoonlightDetailReflectsPairingCancelAndStreamingActions() {
        let host = ConnectionSummary(
            id: "ml-1",
            name: "Gaming PC",
            address: "192.0.2.30",
            live: .stale,
            boundSlotId: nil,
            kind: .moonlight
        )
        var pairingFacts = ConnectionsFacts()
        pairingFacts.moonlight.pairingInFlight = ["ml-1"]
        let pairingState = pcDetailPageState(
            PcDetailInputs(connectionId: "ml-1", connections: [host], slots: [], connectionsFacts: pairingFacts),
            words: .app
        )
        guard case let .loaded(pairingDetail) = pairingState else {
            return XCTFail("expected loaded Moonlight PC detail while pairing")
        }
        XCTAssertEqual(pairingDetail.statusText, L10n.app.pairingEllipsis)
        XCTAssertEqual(pairingDetail.primaryLabel, L10n.app.cancel)
        XCTAssertEqual(pairingDetail.primaryAction, .cancel)

        let pad = ControllerSlot(id: "pad-1", name: "DualSense", boundConnectionId: "ml-1", family: .dualSense)
        let streaming = ConnectionSummary(
            id: "ml-1",
            name: "Gaming PC",
            address: "192.0.2.30",
            live: .connected,
            boundSlotId: "pad-1",
            kind: .moonlight,
            boundSlotIds: ["pad-1"]
        )
        let streamingState = pcDetailPageState(
            PcDetailInputs(connectionId: "ml-1", connections: [streaming], slots: [pad], connectionsFacts: ConnectionsFacts()),
            words: .app
        )
        guard case let .loaded(streamingDetail) = streamingState else {
            return XCTFail("expected loaded Moonlight PC detail while streaming")
        }
        XCTAssertTrue(streamingDetail.canDisconnect)
        XCTAssertTrue(streamingDetail.canForget)
        XCTAssertEqual(streamingDetail.boundPads.map(\.name), ["DualSense"])
        XCTAssertTrue(streamingDetail.forgetConfirm.message.contains("DualSense"))
    }

    func testPcDetailSupportsBindControllerEditAddressAndLiveTelemetryLeaf() {
        let unboundPad = ControllerSlot(id: "pad-2", name: "Xbox Wireless")
        let sat = ConnectionSummary(
            id: "mid:den",
            name: "Den PC",
            address: "192.0.2.20",
            udpPort: 9888,
            live: .connected,
            boundSlotId: nil,
            kind: .satellite,
            boundSlotIds: [],
            maxControllers: 16
        )
        let state = pcDetailPageState(
            PcDetailInputs(connectionId: sat.id, connections: [sat], slots: [unboundPad], connectionsFacts: ConnectionsFacts())
        )
        guard case let .loaded(detail) = state else {
            return XCTFail("expected loaded PC detail")
        }
        XCTAssertTrue(detail.canEditAddress)
        XCTAssertEqual(detail.udpPortText, "9888")
        XCTAssertTrue(detail.canBindController)
        XCTAssertEqual(detail.bindablePads.map(\.id), ["pad-2"])
        XCTAssertTrue(detail.isLive)

        let satRows = pcDetailLiveTelemetryRows(
            connectionId: sat.id,
            isMoonlight: false,
            telemetry: [
                sat.id: HostLiveTelemetry(
                    latencyMs: 3.4,
                    p99LatencyMs: 6.1,
                    settledProtocolVersion: 5,
                    activeControllers: 2,
                    missedAcks: 0
                )
            ]
        )
        XCTAssertEqual(satRows.map(\.id), ["latency", "protocol", "controllers", "missed"])
        XCTAssertEqual(satRows.first?.value, L10n.app.latencyWithP99("3 ms", "6 ms"))

        let moonRows = pcDetailLiveTelemetryRows(
            connectionId: "ml:1",
            isMoonlight: true,
            telemetry: ["ml:1": HostLiveTelemetry(latencyMs: 5.0, activeControllers: 1, moonlightReportsSent: 420)]
        )
        XCTAssertEqual(moonRows.map(\.id), ["latency", "controllers", "reports"])
    }

    func testFoundUnpairedPcDisablesBindControllerAndEditAddress() {
        let pad = ControllerSlot(id: "pad-1", name: "DualSense")
        var discovered = ConnectionSummary(
            id: "mid:new-pc",
            name: "New PC",
            address: "192.0.2.50",
            live: .found,
            boundSlotId: nil,
            kind: .satellite,
            record: .none
        )
        let state = pcDetailPageState(
            PcDetailInputs(connectionId: discovered.id, connections: [discovered], slots: [pad], connectionsFacts: ConnectionsFacts())
        )
        guard case let .loaded(detail) = state else {
            return XCTFail("expected loaded PC detail")
        }
        XCTAssertFalse(detail.canBindController, "unpaired .found PCs must not expose + Bind a controller")
        XCTAssertFalse(detail.canEditAddress)
        XCTAssertFalse(detail.canForget)
        XCTAssertNil(detail.screen)

        discovered.record = .unpaired
        let remembered = pcDetailPageState(
            PcDetailInputs(connectionId: discovered.id, connections: [discovered], slots: [pad], connectionsFacts: ConnectionsFacts())
        )
        guard case let .loaded(kept) = remembered else {
            return XCTFail("expected loaded PC detail")
        }
        XCTAssertTrue(kept.canEditAddress, "a PC of this Mac's list keeps its page")
        XCTAssertTrue(kept.canForget)
        XCTAssertNotNil(kept.screen)
        XCTAssertEqual(kept.primaryAction, .pair)
    }

    func testBackendUnavailableSurfacesWarningOnPcCardAndPcDetailWhileHealthyIdleStaysCalm() {
        let healthyIdle = ConnectionSummary(
            id: "sat-idle",
            name: "Healthy PC",
            live: .connected,
            boundSlotId: nil,
            backendUnavailable: false
        )
        let healthyCard = homePcCardModel(healthyIdle, slots: [], pairingInFlight: false, words: .app)
        XCTAssertEqual(healthyCard.visual.statusTone, DishTheme.success)
        XCTAssertEqual(healthyCard.visual.sessionLabel, L10n.app.session)
        XCTAssertEqual(healthyCard.visual.sessionValue, L10n.app.online)
        let healthyState = pcDetailPageState(
            PcDetailInputs(connectionId: healthyIdle.id, connections: [healthyIdle], slots: [], connectionsFacts: ConnectionsFacts()),
            words: .app
        )
        guard case let .loaded(healthyDetail) = healthyState else {
            return XCTFail("expected loaded healthy PC detail")
        }
        XCTAssertNil(healthyDetail.capabilities.backendLabel)

        let broken = ConnectionSummary(
            id: "sat-broken",
            name: "No Driver PC",
            live: .connected,
            boundSlotId: nil,
            backendUnavailable: true
        )
        let brokenCard = homePcCardModel(broken, slots: [], pairingInFlight: false, words: .app)
        XCTAssertEqual(brokenCard.visual.statusTone, DishTheme.warning)
        XCTAssertEqual(brokenCard.visual.sessionLabel, L10n.app.virtualControllers)
        XCTAssertEqual(brokenCard.visual.sessionValue, L10n.app.unavailableLabel)
        XCTAssertEqual(brokenCard.visual.sessionTone, DishTheme.warning)
        let brokenState = pcDetailPageState(
            PcDetailInputs(connectionId: broken.id, connections: [broken], slots: [], connectionsFacts: ConnectionsFacts()),
            words: .app
        )
        guard case let .loaded(brokenDetail) = brokenState else {
            return XCTFail("expected loaded unavailable PC detail")
        }
        XCTAssertEqual(brokenDetail.capabilities.backendLabel, L10n.app.virtualControllers)
        XCTAssertEqual(brokenDetail.capabilities.backendValue, L10n.app.unavailableLabel)
        XCTAssertEqual(brokenDetail.capabilities.backendTone, DishTheme.warning)
    }

    /// MAC-24: When switching protocol changes the unified PC's winning ID, PcDetailPage stays loaded
    /// via `alternateIds` instead of flashing a missing-PC state.
    func testPcDetailResolvesMergedRowByAlternateIdAfterProtocolSwitch() {
        let moonlightWinner = ConnectionSummary(
            id: "moonlight:192.168.1.20",
            name: "Den PC",
            address: "192.168.1.20",
            live: .ready,
            boundSlotId: nil,
            kind: .moonlight,
            availableProtocols: [.satellite, .moonlight],
            vendor: .apollo,
            preferredProtocol: .moonlight,
            record: .paired,
            alternateIds: ["mid:pc-1"]
        )
        let state = pcDetailPageState(
            PcDetailInputs(
                connectionId: "mid:pc-1",
                connections: [moonlightWinner],
                slots: [],
                connectionsFacts: ConnectionsFacts()
            ),
            words: .app
        )
        guard case let .loaded(detail) = state else {
            return XCTFail("expected loaded PC detail matched through alternateIds")
        }
        XCTAssertEqual(detail.id, "moonlight:192.168.1.20")
        XCTAssertTrue(detail.isMoonlight)
        XCTAssertEqual(detail.advanced?.preferredProtocol, .moonlight)
    }
}
