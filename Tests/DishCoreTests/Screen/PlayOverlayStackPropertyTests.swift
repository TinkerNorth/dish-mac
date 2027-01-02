// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishTestSupport
import XCTest

/// Deterministic stateful model-checking suite for `PlayOverlayStack`
/// verifying LIFO layer invariants, zero duplicate stacking, hold non-fabrication,
/// and finite Escape/Back convergence.
final class PlayOverlayStackPropertyTests: XCTestCase {

    func testPlayOverlayStackInvariantsAcrossThreeThousandRandomSequences() {
        let seed = PropGen.defaultSeed() ^ 0x0E81_A702
        var gen = PropGen(seed: seed)

        for seq in 0 ..< 3000 {
            var stack = PlayOverlayStack()
            var trace: [String] = []
            let steps = gen.nextInt(in: 8 ... 25)
            for _ in 0 ..< steps {
                let (event, label) = randomEvent(&gen)
                trace.append(label)
                let before = stack
                let result = reducePlayOverlay(before, event)
                stack = result.state
                assertInvariants(
                    before: before,
                    event: event,
                    after: stack,
                    ctx: { PropGen.failureContext(seed: seed, sequence: seq, trace: trace, message: $0) }
                )
            }
            assertCancelConverges(from: stack, seed: seed, seq: seq, trace: trace)
        }
    }

    private func assertInvariants(
        before: PlayOverlayStack,
        event: PlayOverlayEvent,
        after: PlayOverlayStack,
        ctx: (String) -> String
    ) {
        let submenuCount = after.layers.filter(\.isSubmenu).count
        let confirmCount = after.layers.filter(\.isConfirmation).count
        XCTAssertLessThanOrEqual(submenuCount, 1, ctx("duplicate submenus stacked"))
        XCTAssertLessThanOrEqual(confirmCount, 1, ctx("duplicate confirmations stacked"))
        if let subIdx = after.layers.firstIndex(where: \.isSubmenu),
           let confIdx = after.layers.firstIndex(where: \.isConfirmation)
        {
            XCTAssertGreaterThan(confIdx, subIdx, ctx("confirmation must always sit above submenu"))
        }
        XCTAssertEqual(
            after.shouldAutoHideTimerRun,
            after.isCommandBarVisible && after.layers.isEmpty && after.holds.isEmpty,
            ctx("shouldAutoHideTimerRun contract broken")
        )
        switch event {
        case .setHold, .openConfirmation:
            if !before.isCommandBarVisible {
                XCTAssertFalse(after.isCommandBarVisible, ctx("\(event) fabricated command bar visibility"))
            }
        case .autoHideTimerFired:
            if !before.shouldAutoHideTimerRun {
                XCTAssertEqual(after, before, ctx("autoHideTimerFired mutated stack while blocked"))
            }
        case .sessionEnded:
            XCTAssertFalse(after.isCommandBarVisible, ctx("sessionEnded left bar open"))
            XCTAssertTrue(after.layers.isEmpty, ctx("sessionEnded left layers"))
            XCTAssertTrue(after.holds.isSubset(of: [.voiceOver]), ctx("sessionEnded kept non-VoiceOver hold"))
        default:
            break
        }
    }

    private func assertCancelConverges(from initial: PlayOverlayStack, seed: UInt64, seq: Int, trace: [String]) {
        var cur = initial
        cur.holds.remove(.appKitMenu)
        let budget = cur.layers.count + 2
        for _ in 0 ..< budget {
            if !cur.isCommandBarVisible, cur.layers.isEmpty {
                break
            }
            cur = reducePlayOverlay(cur, .cancelPressed(hasOpenAppKitMenu: false, isFullScreen: false, summonWhenEmpty: false)).state
        }
        let barMsg = PropGen.failureContext(seed: seed, sequence: seq, trace: trace, message: "cancel did not hide bar")
        let layerMsg = PropGen.failureContext(seed: seed, sequence: seq, trace: trace, message: "cancel did not drain layers")
        XCTAssertFalse(cur.isCommandBarVisible, barMsg)
        XCTAssertTrue(cur.layers.isEmpty, layerMsg)
    }

    private func randomEvent(_ gen: inout PropGen) -> (PlayOverlayEvent, String) {
        let submenus = PlayOverlaySubmenu.allCases
        let holds: [PlayOverlayAutoHideHold] = [.hover, .keyboardFocus, .appKitMenu, .voiceOver, .popover(.audioStream)]
        let confs: [PlayOverlayConfirmation] = [
            .closeApp(appId: "a", appName: "Hades", viewerCount: 1),
            .forceCloseApp(appId: "a", appName: "Hades"),
            .takeOverStream(connectionId: "pc1", appId: nil)
        ]
        switch gen.nextInt(in: 0 ... 11) {
        case 0: return (.summon, "summon")
        case 1: return (.hideCommandBar, "hide")
        case 2: return (.toggleCommandBar, "toggleBar")
        case 3:
            let s = gen.pick(from: submenus)
            return (.openSubmenu(s), "open(\(s))")
        case 4:
            let s = gen.pick(from: submenus)
            return (.closeSubmenu(s), "close(\(s))")
        case 5:
            let s = gen.pick(from: submenus)
            return (.toggleSubmenu(s), "toggle(\(s))")
        case 6: return (.openConfirmation(gen.pick(from: confs)), "confirm")
        case 7: return (.dismissConfirmation, "dismissConfirm")
        case 8:
            let hold = gen.pick(from: holds)
            let on = gen.nextBool()
            return (.setHold(hold, active: on), "hold(\(hold)=\(on))")
        case 9:
            let ev = PlayOverlayEvent.cancelPressed(
                hasOpenAppKitMenu: gen.nextBool(),
                isFullScreen: gen.nextBool(),
                summonWhenEmpty: gen.nextBool()
            )
            return (ev, "cancel")
        case 10: return (.autoHideTimerFired, "autoHide")
        default: return (.sessionEnded, "sessionEnded")
        }
    }
}
