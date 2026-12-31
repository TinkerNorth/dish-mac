// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishEngine
import SwiftUI
import XCTest
@testable import Dish

/// Verifies `HomeBindingCard` worst-first status ladder, slot numbering, live rates vs Paused,
/// and recovery actions (`B1`–`B29`, `contracts/binding-card.json`).
final class BindingCardMappersTests: XCTestCase {

    private func satellite(
        id: String = "mid:den",
        name: String = "Den PC",
        live: LinkState = .connected,
        boundSlotIds: [String] = ["pad-1"],
        maxControllers: Int = 16,
        mouseDeny: String? = nil
    ) -> ConnectionSummary {
        ConnectionSummary(
            id: id,
            name: name,
            address: "192.0.2.10",
            live: live,
            boundSlotId: boundSlotIds.first,
            compat: .current,
            kind: .satellite,
            boundSlotIds: boundSlotIds,
            maxControllers: maxControllers,
            mouseControlDenyReason: mouseDeny
        )
    }

    private func boundPad(
        id: String = "pad-1",
        to conn: ConnectionSummary,
        connected: Bool = true
    ) -> ControllerSlot {
        let ds = PickableType(id: 2, slug: "dualsense", name: "DualSense", shortName: "DualSense", description: "")
        return ControllerSlot(
            id: id,
            name: "DualSense",
            boundConnectionId: conn.id,
            boundStatus: conn,
            capabilities: ControllerCapabilities(hasMotion: true, hasTouchpad: true, hasRumble: true, hasLightbar: true, hasMic: true),
            emulation: SlotEmulation(type: 2, isOverride: false, offered: [ds]),
            family: .dualSense,
            isConnected: connected
        )
    }

    func testHealthyStreamingCardShowsRouteSlotAndLiveRates() {
        let pc = satellite()
        let pad = boundPad(to: pc)
        let card = homeBindingCard(pad, inputs: HomeInputs(slots: [pad], connections: [pc]))
        XCTAssertEqual(card.visual.routeDetail, "→ Den PC")
        XCTAssertEqual(card.visual.statusMark, .dot)
        XCTAssertEqual(card.visual.statusText, L10n.app.streaming)
        XCTAssertEqual(card.visual.slotValue, "1 of 16")
        XCTAssertEqual(card.commandSpec, BindingCardCommandSpec())

        let rates = bindingCardLiveRates(
            context: card.ratesContext,
            telemetry: InputTelemetry(pads: ["pad-1": PadRates(reportHz: 500, motionHz: 250)]),
            hostTelemetry: [pc.id: HostLiveTelemetry(latencyMs: 3.8)]
        )
        XCTAssertEqual(rates.text, "500 Hz · 250 Hz · 4 ms")
        XCTAssertEqual(rates.items.compactMap(\.symbol), ["gamecontroller.fill", "gyroscope"])
        XCTAssertEqual(rates.help, "Input 500 Hz, Motion 250 Hz, Latency 4 ms")
        XCTAssertTrue(rates.isLive)
    }

    func testActiveGlyphsFollowSwitchesAndRuntimeVerdicts() {
        let pc = satellite()
        var pad = boundPad(to: pc)
        pad.typeFeatures = TypeFeatureFacts(
            motion: true,
            touchpad: true,
            rumble: true,
            lightbar: true,
            triggerEffects: false,
            playerLeds: false,
            mic: true,
            speaker: true
        )
        pad.hostProbe = HostProbeFacts(mouseControl: true, rumble: true, mic: true, speaker: true)
        let live = homeBindingCard(pad, inputs: HomeInputs(connections: [pc]))
        XCTAssertEqual(live.visual.features.sent.items.map(\.id), ["gamepad", "motion", "touchpad"])
        XCTAssertEqual(live.visual.features.received.items.map(\.id), ["rumble", "lightbar"])
        XCTAssertTrue(live.visual.features.sent.spoken.contains(pc.name))
        pad.preferences.touchpad = .mouse
        pad.preferences.lightbar = false
        pad.motionStatus = MotionBackendStatus(sinkSupportedForType: true, backendOk: false)
        let surface = ControllerSurfaceFacts(forwarding: ForwardingFlags(rumble: false))
        let limited = homeBindingCard(pad, inputs: HomeInputs(connections: [pc], surface: surface))
        XCTAssertEqual(limited.visual.features.sent.items.map(\.id), ["gamepad"])
        XCTAssertTrue(limited.visual.features.received.items.isEmpty)
        let waiting = homeBindingCard(boundPad(to: pc, connected: false), inputs: HomeInputs(connections: [pc]))
        XCTAssertTrue(waiting.visual.features.sent.items.isEmpty)
        XCTAssertEqual(waiting.visual.emulateTone, DishTheme.muted)
        XCTAssertEqual(waiting.visual.editBindingLabel, L10n.app.editBinding)
    }

    func testNoSampleDoesNotClaimAZeroReportRate() {
        let pc = satellite()
        let card = homeBindingCard(boundPad(to: pc), inputs: HomeInputs(connections: [pc]))
        let rates = bindingCardLiveRates(context: card.ratesContext, telemetry: InputTelemetry(), hostTelemetry: [:])
        XCTAssertEqual(rates.text, "–")
    }

    func testNeedsPairingStoppedRespondingAndPcFullStatusesFollowWorstFirstLadder() {
        for live in [LinkState.stale, .found] {
            let unpaired = satellite(live: live)
            let b14 = homeBindingCard(boundPad(to: unpaired), inputs: HomeInputs(connections: [unpaired]))
            XCTAssertEqual(b14.visual.statusText, L10n.app.needsPairing)
            XCTAssertEqual(b14.commandSpec, BindingCardCommandSpec(fix: .pair))
        }

        let unstable = satellite(live: .unstable)
        let b15 = homeBindingCard(boundPad(to: unstable), inputs: HomeInputs(connections: [unstable]))
        XCTAssertEqual(b15.visual.statusText, L10n.app.stoppedResponding)
        XCTAssertEqual(b15.commandSpec, BindingCardCommandSpec(fix: .reconnect))

        let fullMoon = ConnectionSummary(
            id: "ml:1",
            name: "Apollo",
            live: .connected,
            boundSlotId: "other-1",
            kind: .moonlight,
            boundSlotIds: ["other-1", "other-2", "other-3", "other-4"],
            maxControllers: 4
        )
        let b17 = homeBindingCard(boundPad(to: fullMoon), inputs: HomeInputs(connections: [fullMoon]))
        XCTAssertEqual(b17.visual.statusText, L10n.app.noFreeSlot)
        XCTAssertEqual(b17.visual.slotValue, L10n.app.pcFullNOfN(4, 4))
        XCTAssertEqual(b17.commandSpec, BindingCardCommandSpec(primary: .bindElsewhere))
    }

    func testFailedApplyOffersTryAgainAndPausedRates() {
        let pc = satellite()
        let pad = boundPad(to: pc)
        let refused = BindingTarget(connectionId: pc.id, emulation: SlotEmulation(type: 2, isOverride: true, offered: []))
        let card = homeBindingCard(pad, inputs: HomeInputs(slots: [pad], connections: [pc], rejected: [pad.id: refused]))
        XCTAssertEqual(card.visual.statusMark, .cross)
        XCTAssertEqual(card.visual.statusText, L10n.app.couldntApply)
        XCTAssertEqual(card.commandSpec, BindingCardCommandSpec(primary: .tryAgain))

        let paused = bindingCardLiveRates(context: card.ratesContext, telemetry: InputTelemetry(), hostTelemetry: [:])
        XCTAssertEqual(paused.text, L10n.app.pausedLabel)
        XCTAssertFalse(paused.isLive)
    }

    func testHomeRetainsTheRefusedRouteForRetryAfterTheHubReleasedThePad() throws {
        let pc = satellite(boundSlotIds: [])
        let pad = ControllerSlot(id: "pad-1", name: "DualSense")
        let emulation = SlotEmulation(type: 2, isOverride: true, offered: [])
        let refused = BindingTarget(connectionId: pc.id, emulation: emulation)
        let home = homePageState(HomeInputs(slots: [pad], connections: [pc], rejected: [pad.id: refused]))
        XCTAssertTrue(home.controllers.isEmpty)
        let card = try XCTUnwrap(home.bindings.first)
        XCTAssertEqual(card.boundConnectionId, pc.id)
        XCTAssertEqual(card.visual.statusText, L10n.app.couldntApply)
        XCTAssertEqual(card.visual.routeDetail, "→ Den PC")
        XCTAssertEqual(card.visual.emulateValue, L10n.app.typeNumber(2))
        XCTAssertEqual(card.commandSpec.primary, .tryAgain)
        XCTAssertFalse(card.isStreaming)
    }

    func testAnotherPCsFailureCannotReplaceALiveRouteOrReviveAForgottenPC() {
        let pc = satellite()
        let pad = boundPad(to: pc)
        let other = satellite(id: "other", name: "Other", boundSlotIds: [])
        let refused = BindingTarget(connectionId: other.id, emulation: SlotEmulation(type: 1, isOverride: true, offered: []))
        let active = homePageState(HomeInputs(slots: [pad], connections: [pc, other], rejected: [pad.id: refused]))
        XCTAssertEqual(active.bindings.first?.boundConnectionId, pc.id)
        XCTAssertEqual(active.bindings.first?.visual.statusText, L10n.app.streaming)
        let free = ControllerSlot(id: pad.id, name: pad.name)
        let forgotten = homePageState(HomeInputs(slots: [free], connections: [pc], rejected: [pad.id: refused]))
        XCTAssertTrue(forgotten.bindings.isEmpty)
        XCTAssertEqual(forgotten.controllers.map(\.id), [free.id])
    }

    func testWaitingStatesAndMultipleFeatureProblemsCollapseToNProblemsWithSeeAll() {
        let offlinePc = satellite(live: .saved)
        let b11 = homeBindingCard(boundPad(to: offlinePc), inputs: HomeInputs(connections: [offlinePc]))
        XCTAssertEqual(b11.visual.statusText, L10n.app.waitingForPc)
        XCTAssertEqual(b11.visual.slotValue, L10n.app.waiting)

        let pc = satellite(mouseDeny: ProtocolConstants.hostDenyDisabledByHost)
        var pad = boundPad(to: pc)
        pad.preferences.mic = true
        pad.preferences.touchpad = .mouse
        let b22 = homeBindingCard(pad, inputs: HomeInputs(slots: [pad], connections: [pc], micPermitted: false))
        XCTAssertEqual(b22.visual.statusText, L10n.app.nProblems(2))
        XCTAssertEqual(b22.commandSpec, BindingCardCommandSpec(fix: .seeAll))
        XCTAssertTrue(b22.isStreaming)
    }

    func testNeedsDirectB28SpeakerRefusedAndFeatureWarningsAheadOfWaitingStates() {
        let pc = satellite(live: .connected)
        var directPad = boundPad(to: pc)
        var standardPath = SlotInputPath(source: .standard, reason: .macOSReads)
        standardPath.picks = [.standard, .direct]
        let b20 = homeBindingCard(
            directPad,
            inputs: HomeInputs(
                slots: [directPad],
                connections: [pc],
                surface: ControllerSurfaceFacts(inputPaths: [directPad.id: standardPath])
            )
        )
        XCTAssertEqual(b20.visual.statusText, L10n.app.needsDirect)
        XCTAssertEqual(b20.commandSpec, BindingCardCommandSpec(fix: .switchToDirect))

        directPad.preferences.speaker = true
        directPad.audio = ControllerAudioState(playbackRefused: true)
        let b28 = homeBindingCard(directPad, inputs: HomeInputs(slots: [directPad], connections: [pc]))
        XCTAssertEqual(b28.visual.statusText, L10n.app.speakerIsntPlaying)
        XCTAssertEqual(b28.commandSpec, BindingCardCommandSpec(fix: .seeWhy))

        let waitingPc = satellite(live: .saved)
        var guessedPath = SlotInputPath(source: .standard, reason: .macOSReads)
        guessedPath.layoutGuessed = true
        let guessedPad = boundPad(to: waitingPc)
        let guessedWhileWaiting = homeBindingCard(
            guessedPad,
            inputs: HomeInputs(
                slots: [guessedPad],
                connections: [waitingPc],
                surface: ControllerSurfaceFacts(inputPaths: [guessedPad.id: guessedPath])
            )
        )
        XCTAssertEqual(guessedWhileWaiting.visual.statusText, L10n.app.layoutGuessed)
        XCTAssertEqual(guessedWhileWaiting.visual.slotValue, L10n.app.waiting)
        XCTAssertFalse(guessedWhileWaiting.isStreaming)
    }
}
