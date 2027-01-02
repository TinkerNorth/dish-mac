// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishTestSupport
import Foundation
import XCTest
@testable import Dish

/// Deterministic stateful model-checking suite for `NavigationMachine`
/// verifying stack non-empty dictionary storage, leave-guard integrity,
/// finite pop convergence, and complete entity pruning across all tabs.
final class NavigationMachinePropertyTests: XCTestCase {

    func testNavigationMachineInvariantsAcrossTwoThousandRandomSequences() {
        let seed = PropGen.defaultSeed() ^ 0x4A71_0008
        var gen = PropGen(seed: seed)
        let slotIds = ["slot-1", "slot-2", "slot-3"]
        let connIds = ["pc-1", "pc-2", "pc-3"]

        for seq in 0 ..< 2000 {
            var state = NavigationState()
            var trace: [String] = []
            let steps = gen.nextInt(in: 10 ... 30)
            for _ in 0 ..< steps {
                let (event, label) = randomEvent(&gen, slotIds: slotIds, connIds: connIds)
                trace.append(label)
                let before = state
                let step = reduceNavigation(before, event)
                state = step.state
                assertInvariants(
                    before: before,
                    event: event,
                    after: state,
                    ctx: { PropGen.failureContext(seed: seed, sequence: seq, trace: trace, message: $0) }
                )
            }
            assertPopConverges(from: state, seed: seed, seq: seq, trace: trace)
        }
    }

    private func assertInvariants(
        before: NavigationState,
        event: NavigationEvent,
        after: NavigationState,
        ctx: (String) -> String
    ) {
        XCTAssertTrue(after.paths.values.allSatisfy { !$0.isEmpty }, ctx("paths dictionary must never keep empty stacks"))
        XCTAssertEqual(after.railCollapsed, after.railPinnedCollapsed || after.railAutoCollapsed, ctx("railCollapsed invariant"))
        if !after.leaveGuarded {
            XCTAssertNil(after.pendingLeaveGuard, ctx("pendingLeaveGuard without leaveGuarded"))
        }
        if event == .leaveGuard(.stay) {
            XCTAssertEqual(after.destination, before.destination, ctx("stay must keep destination"))
            XCTAssertEqual(after.path, before.path, ctx("stay must keep path"))
            XCTAssertNil(after.pendingLeaveGuard, ctx("stay must clear pending move"))
        }
        if case let .pruneMissingControllers(valid) = event {
            for page in after.paths.values.flatMap(\.self) {
                switch page {
                case let .controller(id), let .editBinding(id, _), let .deadZones(id),
                     let .checkButtons(id), let .inspector(id):
                    XCTAssertTrue(valid.contains(id), ctx("dangling controller page \(id) after prune"))
                default:
                    break
                }
            }
        }
        if case let .pruneMissingConnections(valid) = event {
            for page in after.paths.values.flatMap(\.self) {
                switch page {
                case let .pcDetail(id, _), let .appLibrary(id):
                    XCTAssertTrue(valid.contains(id), ctx("dangling connection page \(id) after prune"))
                default:
                    break
                }
            }
        }
    }

    private func assertPopConverges(from initial: NavigationState, seed: UInt64, seq: Int, trace: [String]) {
        var cur = initial
        let depth = cur.path.count
        for _ in 0 ..< depth {
            // NAV-MAC-4 intentionally re-arms leaveGuarded when popping back onto a dirty EditBinding.
            cur = reduceNavigation(cur, .guardLeave(false)).state
            cur = reduceNavigation(cur, .pop).state
        }
        XCTAssertTrue(cur.path.isEmpty, PropGen.failureContext(seed: seed, sequence: seq, trace: trace, message: "pop did not drain path"))
    }

    private func randomEvent(_ gen: inout PropGen, slotIds: [String], connIds: [String]) -> (NavigationEvent, String) {
        let dests = Destination.allCases
        let pages: [Page] = [
            .diagnostics, .crashReport, .licenses, .help, .support,
            .controller(slotId: gen.pick(from: slotIds)),
            .editBinding(slotId: gen.pick(from: slotIds), preselectedConnectionId: nil),
            .pcDetail(connectionId: gen.pick(from: connIds)),
            .appLibrary(connectionId: gen.pick(from: connIds)),
            .deadZones(slotId: gen.pick(from: slotIds)),
            .setup(seedSlotId: gen.nextBool() ? gen.pick(from: slotIds) : nil)
        ]
        switch gen.nextInt(in: 0 ... 14) {
        case 0: return (.select(gen.pick(from: dests)), "select")
        case 1: return (.push(gen.pick(from: pages)), "push")
        case 2: return (.pop, "pop")
        case 3: return (.popToDepth(gen.nextInt(in: 0 ... 4)), "popToDepth")
        case 4: return (.popToRoot, "popToRoot")
        case 5: return (.toggleRail, "toggleRail")
        case 6: return (.windowMetricsChanged(windowWidth: CGFloat(gen.nextInt(in: 500 ... 1600)), cardWidth: 320), "metrics")
        case 7: return (.guardLeave(gen.nextBool()), "guard")
        case 8: return (.leaveGuard(gen.nextBool() ? .stay : .leave), "guardAns")
        case 9: return (.external(gen.nextBool() ? .showDestination(gen.pick(from: dests)) : .showPage(gen.pick(from: pages))), "ext")
        case 10: return (.openSetup(seedSlotId: gen.nextBool() ? gen.pick(from: slotIds) : nil), "openSetup")
        case 11: return (.openAppLibrary(connectionId: gen.pick(from: connIds)), "openLib")
        case 12: return (.setupEnded(gen.nextBool() ? .applied : .exited), "setupEnd")
        case 13: return (.pruneMissingControllers(validSlotIds: Set(slotIds.filter { _ in gen.nextBool() })), "pruneCtrl")
        default: return (.pruneMissingConnections(validConnectionIds: Set(connIds.filter { _ in gen.nextBool() })), "pruneConn")
        }
    }
}
