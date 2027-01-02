// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishTestSupport
import XCTest

/// Deterministic stateful model-checking suite for `MoonlightSessionMachine`
/// verifying total transitions, single-resume anti-looping, stop termination
/// contract, and convergence predicates.
final class MoonlightSessionMachinePropertyTests: XCTestCase {

    func testMoonlightSessionMachineInvariantsAcrossThreeThousandRandomSequences() {
        let seed = PropGen.defaultSeed() ^ 0x400A_1104
        var gen = PropGen(seed: seed)

        for seq in 0 ..< 3000 {
            var state = MoonlightSessionMachineState()
            var trace: [String] = []
            let steps = gen.nextInt(in: 8 ... 28)
            for _ in 0 ..< steps {
                let (event, label) = randomEvent(&gen)
                trace.append(label)
                let before = state
                let reduced = reduceMoonlightSession(before, event)
                if let next = reduced.next {
                    state = next
                }
                assertInvariants(
                    before: before,
                    event: event,
                    after: state,
                    effects: reduced.effects,
                    ctx: { PropGen.failureContext(seed: seed, sequence: seq, trace: trace, message: $0) }
                )
            }
            let stop = reduceMoonlightSession(state, .stopRequested)
            let stopCtx: (String) -> String = { PropGen.failureContext(seed: seed, sequence: seq, trace: trace + ["stop"], message: $0) }
            XCTAssertEqual(stop.next, MoonlightSessionMachineState(), stopCtx("stopRequested must always reset to idle"))
            let expectedTerminate = state.phase == .streaming || state.phase == .controlConnecting
            XCTAssertEqual(stop.effects.contains(.sendTermination), expectedTerminate, stopCtx("sendTermination effect mismatch"))
        }
    }

    private func assertInvariants(
        before: MoonlightSessionMachineState,
        event: MoonlightSessionEvent,
        after: MoonlightSessionMachineState,
        effects: [MoonlightSessionEffect],
        ctx: (String) -> String
    ) {
        let needsStart = moonlightSessionNeedsStart(after.phase)
        XCTAssertEqual(needsStart, moonlightConverge(phase: after.phase, wantedPads: 1) == .open, ctx("converge/needsStart mismatch"))
        let zeroAction = moonlightConverge(phase: after.phase, wantedPads: 0)
        XCTAssertEqual(zeroAction, after.phase == .streaming ? .cancel : .release, ctx("zero-pad converge mismatch"))

        if event == .stopRequested {
            XCTAssertEqual(after.phase, .idle, ctx("stopRequested must land in idle"))
            XCTAssertFalse(after.resuming, ctx("stopRequested must clear resuming"))
        }
        if before.phase == .launching, case let .launchBusy(resumable) = event {
            if !resumable || before.resuming {
                XCTAssertEqual(after.phase, .failed(.appAlreadyRunning), ctx("second or non-resumable busy must fail"))
                XCTAssertEqual(effects, [.teardown, .notifyFailure], ctx("busy failure effects"))
            } else {
                XCTAssertEqual(after.phase, .launching, ctx("resumable busy stays launching"))
                XCTAssertTrue(after.resuming, ctx("resumable busy sets resuming"))
            }
        }
        if case let .rtsp(step) = before.phase, event == .rtspStepOk {
            if let nextStep = MoonlightRtspStep(rawValue: step.rawValue + 1) {
                XCTAssertEqual(after.phase, .rtsp(nextStep), ctx("RTSP step must advance monotonically"))
                XCTAssertEqual(effects, [.sendRtsp(nextStep)], ctx("RTSP next step effect"))
            } else {
                XCTAssertEqual(after.phase, .controlConnecting, ctx("play must advance to controlConnecting"))
                XCTAssertEqual(effects, [.connectControl], ctx("play must connectControl"))
            }
        }
    }

    private func randomEvent(_ gen: inout PropGen) -> (MoonlightSessionEvent, String) {
        switch gen.nextInt(in: 0 ... 13) {
        case 0: return (.startRequested, "start")
        case 1:
            let p = gen.nextBool(), r = gen.nextBool(), ch = gen.nextBool()
            return (.serverInfoOk(paired: p, remembered: r, identityChanged: ch), "info(\(p),\(r),\(ch))")
        case 2: return (.serverInfoFailed, "infoFail")
        case 3: return (.noAppsAvailable, "noApps")
        case 4: return (.pickedAppRemoved, "appRemoved")
        case 5: return (.launchOk, "launchOk")
        case 6: return (.launchFailed, "launchFail")
        case 7:
            let res = gen.nextBool()
            return (.launchBusy(resumable: res), "busy(\(res))")
        case 8: return (.rtspReady, "rtspReady")
        case 9: return (.rtspStepOk, "rtspOk")
        case 10: return (.rtspFailed, "rtspFail")
        case 11: return (.controlConnected, "ctrlOk")
        case 12: return (.controlLost, "ctrlLost")
        default: return (gen.nextBool() ? .hostTerminated : .stopRequested, "end")
        }
    }
}
