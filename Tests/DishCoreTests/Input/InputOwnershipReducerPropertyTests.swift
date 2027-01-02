// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishTestSupport
import XCTest

/// Exhaustive + randomized property verification of `InputOwnershipReducer`
/// including D-117 display-sleep non-suppression and overlay isolation laws.
final class InputOwnershipReducerPropertyTests: XCTestCase {

    func testInputOwnershipInvariantsExhaustivelyAndAcrossThreeThousandRandomTrials() {
        for active in [false, true] {
            for keyWin in [false, true] {
                for asleep in [false, true] {
                    for mode in [ScreenSessionMode.game, .desktop] {
                        for overlay in [false, true] {
                            for pad in [false, true] {
                                let facts = InputOwnershipFacts(
                                    isPlaySurfaceActive: active,
                                    isPlayKeyWindow: keyWin,
                                    displaysAsleep: asleep,
                                    sessionMode: mode,
                                    overlayBlockingInput: overlay,
                                    hasPhysicalController: pad
                                )
                                assertOwnershipInvariants(facts, label: "exhaustive")
                            }
                        }
                    }
                }
            }
        }

        let seed = PropGen.defaultSeed() ^ 0x1A90_4003
        var gen = PropGen(seed: seed)
        for seq in 0 ..< 3000 {
            let facts = InputOwnershipFacts(
                isPlaySurfaceActive: gen.nextBool(),
                isPlayKeyWindow: gen.nextBool(),
                displaysAsleep: gen.nextBool(),
                sessionMode: gen.nextBool() ? .game : .desktop,
                overlayBlockingInput: gen.nextBool(),
                hasPhysicalController: gen.nextBool()
            )
            assertOwnershipInvariants(facts, label: PropGen.failureContext(seed: seed, sequence: seq, trace: [], message: "random"))
        }
    }

    private func assertOwnershipInvariants(_ facts: InputOwnershipFacts, label: String) {
        let plan = resolveInputOwnership(facts)
        if !facts.isPlaySurfaceActive {
            XCTAssertEqual(plan.padFeedMode, .bridgePassThrough, label)
            XCTAssertFalse(plan.desktopVirtualMouseEnabled, label)
            XCTAssertFalse(plan.hardwareKbmForwardingEnabled, label)
            XCTAssertFalse(plan.shouldFlushNeutralGamepad, label)
            return
        }
        if facts.overlayBlockingInput {
            XCTAssertEqual(plan.padFeedMode, .suppressedForUi, label)
            XCTAssertFalse(plan.desktopVirtualMouseEnabled, label)
            XCTAssertFalse(plan.hardwareKbmForwardingEnabled, label)
            XCTAssertTrue(plan.shouldFlushNeutralGamepad, label)
            return
        }
        XCTAssertFalse(plan.shouldFlushNeutralGamepad, "D-117: live unobstructed stream must never flush neutral gamepad (\(label))")
        if facts.displaysAsleep {
            XCTAssertFalse(plan.hardwareKbmForwardingEnabled, "D-117: dark display pauses hardware KBM (\(label))")
            XCTAssertNotEqual(plan.padFeedMode, .suppressedForUi, "D-117: dark display never suppresses pad (\(label))")
        }
        if plan.desktopVirtualMouseEnabled {
            XCTAssertEqual(plan.padFeedMode, .playDesktopVirtualMouse, label)
            XCTAssertTrue(facts.hasPhysicalController, label)
        }
    }
}
