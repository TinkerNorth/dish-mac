// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishTestSupport
import Foundation
import XCTest

/// Deterministic stateful model-checking suite for `ScreenSessionReducer`
/// verifying v8 ownership, Guest immunity, 403 granularity, and idempotent teardown.
final class ScreenSessionReducerPropertyTests: XCTestCase {

    func testScreenSessionReducerInvariantsAcrossTwoThousandRandomSequences() {
        let seed = PropGen.defaultSeed() ^ 0x5C8E_E401
        var gen = PropGen(seed: seed)
        let offers = [
            makeOffer(id: 10),
            makeOffer(id: 20),
            makeOffer(id: 30)
        ]

        for seq in 0 ..< 2000 {
            var state = ScreenPcState(
                speaksProtocol8: gen.nextBool(),
                screenGranted: gen.nextBool(),
                maxVirtualDisplays: gen.nextInt(in: 0 ... 2)
            )
            var trace: [String] = []
            let steps = gen.nextInt(in: 6 ... 24)
            for _ in 0 ..< steps {
                let (event, label) = randomEvent(&gen, offers: offers)
                trace.append(label)
                let before = state
                let reduced = reduceScreenSession(before, event)
                state = reduced.state
                assertStepInvariants(
                    before: before,
                    event: event,
                    after: state,
                    effects: reduced.effects,
                    ctx: { PropGen.failureContext(seed: seed, sequence: seq, trace: trace, message: $0) }
                )
            }
            let drop1 = reduceScreenSession(state, .connectionDropped)
            let dropCtx: (String) -> String = { PropGen.failureContext(seed: seed, sequence: seq, trace: trace + ["drop"], message: $0) }
            XCTAssertEqual(drop1.state.ownership, .none, dropCtx("connectionDropped must clear ownership"))
            let drop2 = reduceScreenSession(drop1.state, .connectionDropped)
            XCTAssertEqual(drop2.effects, [], dropCtx("second connectionDropped must be idempotent"))
        }
    }

    private func assertStepInvariants(
        before: ScreenPcState,
        event: ScreenSessionEvent,
        after: ScreenPcState,
        effects: [ScreenSessionEffect],
        ctx: (String) -> String
    ) {
        XCTAssertGreaterThanOrEqual(after.activeViewerCount, 0, ctx("activeViewerCount negative"))
        XCTAssertEqual(after.canStartSeparateScreen, after.resolvedSeparateScreenReason == nil, ctx("separate screen reason mismatch"))
        switch event {
        case let .http201StreamCreated(offer, _, _):
            XCTAssertTrue(after.isSelfStreaming, ctx("201 must mark self streaming"))
            XCTAssertNil(after.joinConflict, ctx("201 must clear joinConflict"))
            XCTAssertEqual(after.playCta, .returnToStream, ctx("201 CTA must be returnToStream"))
            XCTAssertEqual(effects, [.openMediaLane(offer), .openPlaySurface, .autoBindControllers], ctx("201 effects"))
        case .serverStateRefreshed:
            if case .v8 = before.ownership {
                XCTAssertEqual(after.ownership, before.ownership, ctx("Guest snapshot must never tear down active v8 stream"))
            }
            XCTAssertEqual(effects, [], ctx("serverStateRefreshed emits no direct teardown effects"))
        case let .httpError(payload):
            if payload.status == 403, payload.code == ProtocolConstants.screenNotGrantedCode {
                XCTAssertFalse(after.screenGranted, ctx("SCREEN_NOT_GRANTED must revoke grant"))
                XCTAssertEqual(after.ownership, .none, ctx("SCREEN_NOT_GRANTED must clear ownership"))
                XCTAssertEqual(effects, [.revokeScreenGrant, .teardownMediaLane, .closePlaySurface], ctx("SCREEN_NOT_GRANTED effects"))
            } else if payload.status == 403 {
                XCTAssertEqual(after.screenGranted, before.screenGranted, ctx("role-scoped 403 must never revoke grant"))
                XCTAssertEqual(after.ownership, before.ownership, ctx("role-scoped 403 must preserve ownership"))
            }
        case .connectionDropped, .quitRequested:
            XCTAssertEqual(after.ownership, .none, ctx("drop/quit must clear ownership"))
        default:
            break
        }
    }

    func testScreenPcStateDerivedCapabilitiesReasonsAndPlayCtaMatrix() {
        XCTAssertEqual(ScreenAudioSourceV8(wireName: "app_process"), .appProcess)
        XCTAssertEqual(ScreenAudioSourceV8(wireName: "exclude_voice"), .excludeVoice)
        XCTAssertEqual(ScreenAudioSourceV8(wireName: nil), .systemDefault)

        let physFree = MultiStreamDisplayDto(id: "p1", name: "Main", isVirtual: false, activeStreamCount: 0)
        let physBusy = MultiStreamDisplayDto(id: "p2", name: "Side", isVirtual: false, activeStreamCount: 2)
        var state = ScreenPcState(speaksProtocol8: true, screenGranted: true, displays: [physFree, physBusy])
        XCTAssertEqual(state.unusedPhysicalDisplays.map(\.id), ["p1"])
        XCTAssertEqual(state.activeViewerCount, 2)
        XCTAssertEqual(state.resolvedVirtualUnavailableReason, "driver_not_installed")
        XCTAssertTrue(state.canStartSeparateScreen)
        XCTAssertNil(state.resolvedSeparateScreenReason)

        state.displays = [physBusy]
        state.virtualDisplayDriver = MultiStreamVirtualDisplayDriverDto(available: false, versionState: "unhealthy")
        XCTAssertEqual(state.resolvedVirtualUnavailableReason, "driver_unhealthy")
        XCTAssertEqual(state.resolvedSeparateScreenReason, "driver_unhealthy")

        state.virtualDisplayDriver = MultiStreamVirtualDisplayDriverDto(available: true, versionState: "outdated")
        XCTAssertEqual(state.resolvedVirtualUnavailableReason, "driver_outdated")
        state.virtualDisplayDriver = MultiStreamVirtualDisplayDriverDto(available: true, versionState: "unhealthy")
        XCTAssertEqual(state.resolvedVirtualUnavailableReason, "driver_unhealthy")
        state.virtualDisplayDriver = MultiStreamVirtualDisplayDriverDto(available: true, versionState: "current")
        state.maxVirtualDisplays = 1
        state.activeVirtualDisplays = 1
        XCTAssertEqual(state.resolvedVirtualUnavailableReason, "limit_reached")
        XCTAssertFalse(state.canCreateVirtualDisplay)
        state.activeVirtualDisplays = 0
        XCTAssertNil(state.resolvedVirtualUnavailableReason)
        XCTAssertTrue(state.canCreateVirtualDisplay)

        // All 5 Play CTA branches + other-viewer detection via displays/sessions/streams.
        var ctaState = ScreenPcState(speaksProtocol8: false, screenGranted: true)
        XCTAssertEqual(ctaState.playCta, .play)
        ctaState.serverSnapshot = ScreenStateResponse(video: .cast(target: "tv", name: "TV", sentBy: .other))
        XCTAssertEqual(ctaState.playCta, .openCastRemote)
        ctaState.serverSnapshot = ScreenStateResponse(video: .other)
        XCTAssertEqual(ctaState.playCta, .moveScreenHere)
        ctaState.speaksProtocol8 = true
        XCTAssertEqual(ctaState.playCta, .joinStream)
        ctaState.ownership = .legacy(streamId: 1, video: true, audio: false, audioRoute: .off)
        XCTAssertEqual(ctaState.playCta, .returnToStream)
        ctaState.ownership = .moonlight(hostId: "m1", appId: "1")
        XCTAssertTrue(ctaState.isSelfStreaming)
    }

    private func randomEvent(_ gen: inout PropGen, offers: [ScreenStreamOffer]) -> (ScreenSessionEvent, String) {
        switch gen.nextInt(in: 0 ... 11) {
        case 0:
            let offer = gen.pick(from: offers)
            let route: MultiStreamAudioRoute = gen.pick(from: [.withStream, .deviceOnly, .pcOnly, .off])
            return (.http201StreamCreated(offer: offer, displayId: "disp-1", audioRoute: route), "create(\(offer.id))")
        case 1:
            let route: MultiStreamAudioRoute = gen.pick(from: [.withStream, .deviceOnly, .off])
            return (.httpPatchSucceeded(stream: nil, displayId: "disp-2", audioRoute: route), "patch")
        case 2:
            let id = gen.pick(from: offers).id
            return (.httpDeleteSucceeded(streamId: id), "delete(\(id))")
        case 3:
            let p = ScreenHttpErrorPayload(operation: .createStream, status: 403, code: ProtocolConstants.forbiddenCode)
            return (.httpError(p), "err403Forbidden")
        case 4:
            let p = ScreenHttpErrorPayload(operation: .fetchState, status: 403, code: ProtocolConstants.screenNotGrantedCode)
            return (.httpError(p), "err403NotGranted")
        case 5:
            let p = ScreenHttpErrorPayload(
                operation: .createStream,
                status: 409,
                code: ProtocolConstants.virtualDisplayLimitReachedCode,
                fallbackAttachDisplayId: "disp-1"
            )
            return (.httpError(p), "err409")
        case 6:
            let castPlace = ScreenVideoPlace.cast(target: "tv1", name: "Living Room TV", sentBy: .other)
            let video: ScreenVideoPlace = gen.pick(from: [.none, .other, .selfDevice, castPlace])
            let snap = ScreenStateResponse(epoch: UInt32(gen.nextInt(in: 1 ... 99)), video: video, stream: nil)
            return (.serverStateRefreshed(snap), "refresh(\(video))")
        case 7:
            let keep = gen.nextBool()
            return (.leaveRequested(keepSoundAlone: keep), "leave(keep=\(keep))")
        case 8:
            return (.quitRequested, "quit")
        case 9:
            let id = gen.pick(from: offers).id
            let reason: ScreenEndReason = gen.pick(from: [.adminStopped, .stopped, .shutdown])
            return (.mediaStreamEnded(streamId: id, reason: reason), "end(\(id),\(reason))")
        case 10:
            return (.connectionDropped, "drop")
        default:
            let granted = gen.nextBool()
            return (.grantChanged(granted: granted), "grant(\(granted))")
        }
    }

    private func makeOffer(id: UInt32) -> ScreenStreamOffer {
        ScreenStreamOffer(
            id: id,
            port: 9880,
            salt: String(repeating: "aa", count: 16),
            viewerTag: "1e79070dc43a730d",
            aead: .aes256gcm
        )
    }
}
