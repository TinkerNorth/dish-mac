// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishTestSupport
import XCTest

/// Deterministic stateful model-checking suite for `InputSourceMachine` and
/// Steam Controller link/stick-hold state (`SteamPlan` + `SteamStickHold`).
final class InputSourceMachinePropertyTests: XCTestCase {

    func testInputSourceMachineInvariantsAcrossTwoThousandRandomSequences() {
        let seed = PropGen.defaultSeed() ^ 0x1A50_0005
        var gen = PropGen(seed: seed)
        let models: [DirectModel?] = [
            nil,
            directModel(vendorId: DirectVendor.nintendo, productId: 0x2009),
            directModel(vendorId: DirectVendor.valve, productId: 0x1102),
            directModel(vendorId: DirectVendor.valve, productId: 0x1142)
        ]

        for seq in 0 ..< 2000 {
            var state = InputSourceState.initial
            var nowMs: Int64 = 1000
            var trace: [String] = []
            let steps = gen.nextInt(in: 8 ... 24)
            for _ in 0 ..< steps {
                nowMs += Int64(gen.nextInt(in: 0 ... 3500))
                let (event, label) = randomInputEvent(&gen, nowMs: nowMs, models: models)
                trace.append(label)
                let before = state
                let reduced = reduceInputSource(before, event)
                state = reduced.next
                assertInputInvariants(
                    before: before,
                    event: event,
                    after: state,
                    effects: reduced.effects,
                    ctx: { PropGen.failureContext(seed: seed, sequence: seq, trace: trace, message: $0) }
                )
            }
            let disc = reduceInputSource(state, .disconnected)
            let discCtx: (String) -> String = { PropGen.failureContext(seed: seed, sequence: seq, trace: trace + ["disc"], message: $0) }
            XCTAssertEqual(disc.next, .initial, discCtx("final disconnect must reset to initial"))
            if case .forwarding = state.phase {
                XCTAssertEqual(disc.effects, [.stopForwarding], discCtx("disconnect from forwarding must stopForwarding"))
            } else {
                XCTAssertEqual(disc.effects, [], discCtx("disconnect outside forwarding must emit no effects"))
            }
        }
    }

    func testSteamPlanAndStickHoldInvariantsAcrossOneThousandRandomSequences() {
        let seed = PropGen.defaultSeed() ^ 0x57EA_0005
        var gen = PropGen(seed: seed)
        for genKind in [SteamGeneration.original, .originalOverBluetooth, .triton] {
            for receiver in [false, true] {
                let plan = SteamPlan(generation: genKind, receiver: receiver)
                XCTAssertFalse(plan.onRelease.isEmpty, "every Steam generation must restore/stop on release")
                XCTAssertFalse(plan.onConnect.isEmpty, "every Steam generation must configure on connect")
                XCTAssertEqual(plan.rumbles, genKind == .triton)
                XCTAssertEqual(plan.refreshesLizardMode, genKind == .triton)
            }
        }
        for seq in 0 ..< 1000 {
            runSteamStickHoldSequence(&gen, seed: seed, seq: seq)
        }
    }

    private func runSteamStickHoldSequence(_ gen: inout PropGen, seed: UInt64, seq: Int) {
        var hold = SteamStickHold()
        var trace: [String] = []
        for step in 0 ..< 20 {
            var pkt = [UInt8](repeating: 0, count: 64)
            pkt[0] = 0x01
            pkt[2] = 0x01
            let mode = gen.nextInt(in: 0 ... 2)
            trace.append("m\(mode)@\(step)")
            let btnWord: UInt32 = mode == 0 ? 0 : (mode == 1 ? 0x080000 : 0x880000)
            pkt[8] = UInt8(btnWord & 0xFF)
            pkt[9] = UInt8((btnWord >> 8) & 0xFF)
            pkt[10] = UInt8((btnWord >> 16) & 0xFF)
            for idx in 16 ... 19 {
                pkt[idx] = UInt8(truncatingIfNeeded: gen.nextUInt64())
            }
            let prevHold = hold
            let reading = pkt.withUnsafeBufferPointer { decodeSteamControllerPacket($0, hold: &hold) }
            let ctx: (String) -> String = { PropGen.failureContext(seed: seed, sequence: seq, trace: trace, message: $0) }
            guard case let .state(report, _, _) = reading else {
                XCTFail(ctx("valid state packet failed decode"))
                return
            }
            if mode == 1 {
                XCTAssertEqual(hold, SteamStickHold(), ctx("pad-only mode must centre stick"))
            } else if mode == 2 {
                XCTAssertEqual(hold, prevHold, ctx("interleaved pad+stick must preserve held stick"))
            }
            XCTAssertEqual(report.lx, hold.x, ctx("lx must match hold.x"))
            XCTAssertEqual(report.ly, hold.y, ctx("ly must match hold.y"))
        }
    }

    private func assertInputInvariants(
        before: InputSourceState,
        event: InputSourceEvent,
        after: InputSourceState,
        effects: [InputSourceEffect],
        ctx: (String) -> String
    ) {
        if case .disconnected = event {
            XCTAssertEqual(after, .initial, ctx("disconnected must reset to initial"))
        }
        if case let .userPicked(source) = event, !before.canPick(source) {
            XCTAssertEqual(after, before, ctx("disallowed userPicked must be ignored"))
            XCTAssertEqual(effects, [], ctx("disallowed userPicked must emit no effects"))
        }
        if case .forwarding = before.phase, case .gameControllerResolved = event {
            XCTAssertEqual(after.phase, before.phase, ctx("forwarding phase must stay sticky on late GC resolution"))
            XCTAssertEqual(effects, [], ctx("late GC resolution must not re-forward"))
        }
        if case let .tick(nowMs) = event,
           case .forwarding = before.phase,
           let check = before.check,
           nowMs - check.startedAtMs >= InputCheckWindow.durationMs
        {
            XCTAssertNil(after.check, ctx("expired check must clear"))
            XCTAssertEqual(effects.count, 1, ctx("expired check must emit single verdict"))
        }
    }

    private func randomInputEvent(
        _ gen: inout PropGen,
        nowMs: Int64,
        models: [DirectModel?]
    ) -> (InputSourceEvent, String) {
        switch gen.nextInt(in: 0 ... 7) {
        case 0:
            let gc: GameControllerSupport = gen.pick(from: [.pending, .shows, .doesNotShow])
            let stored: InputSource? = gen.pick(from: [nil, .standard, .direct])
            let facts = PadPathFacts(model: gen.pick(from: models), decodable: gen.nextBool(), gameController: gc, stored: stored)
            return (.connected(facts), "connect")
        case 1:
            let shows = gen.nextBool()
            return (.gameControllerResolved(shows: shows), "gc(\(shows))")
        case 2: return (.standardInputChanged(nowMs: nowMs), "stdIn")
        case 3: return (.directInputChanged(nowMs: nowMs), "dirIn")
        case 4: return (.checkStarted(nowMs: nowMs), "checkStart")
        case 5: return (.tick(nowMs: nowMs), "tick")
        case 6:
            let src: InputSource = gen.nextBool() ? .standard : .direct
            return (.userPicked(src), "pick(\(src))")
        default: return (.disconnected, "disc")
        }
    }
}
