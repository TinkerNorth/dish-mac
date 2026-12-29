// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import XCTest
@testable import Dish

/// The shell's navigation rule, event by event: a rail selection replaces
/// the stack, a page pushes onto it, the rail's collapse is persisted, a
/// request from the menu bar brings the window forward, a guarded page gets
/// first refusal of every move that would take it off screen, the welcome
/// shows on a first run until it is skipped or finished, and the setup walk
/// opens on Home.
final class NavigationMachineTests: XCTestCase {

    private let root = NavigationState()

    // MARK: - Unguarded

    func testSelectingADestinationReplacesTheStack() {
        let next = step(pushed, .select(.connections))
        XCTAssertEqual(next.state.destination, .connections)
        XCTAssertEqual(next.state.path, [])
        XCTAssertEqual(next.effects, [])
    }

    func testSelectingTheDestinationOnScreenClearsItsPushedPages() {
        let next = step(pushed, .select(.settings))
        XCTAssertEqual(next.state, NavigationState(destination: .settings))
    }

    func testSelectingTheRootOnScreenChangesNothing() {
        XCTAssertEqual(step(root, .select(.home)), NavigationStep(state: root, effects: []))
    }

    func testPushingAPageStacksItOnTheDestination() {
        let next = step(root, .push(.licenses))
        XCTAssertEqual(next.state.destination, .home)
        XCTAssertEqual(next.state.path, [.licenses])
        XCTAssertEqual(next.effects, [])
    }

    func testPopRemovesTheTopPage() {
        XCTAssertEqual(step(pushed, .pop).state.path, [.diagnostics])
    }

    func testPopAtTheRootChangesNothing() {
        XCTAssertEqual(step(root, .pop), NavigationStep(state: root, effects: []))
    }

    func testPopToRootClearsTheStackAndKeepsTheDestination() {
        let next = step(pushed, .popToRoot)
        XCTAssertEqual(next.state, NavigationState(destination: .settings))
    }

    func testTogglingTheRailCollapsesItAndPersistsTheChoice() {
        let collapsed = step(root, .toggleRail)
        XCTAssertTrue(collapsed.state.railCollapsed)
        XCTAssertEqual(collapsed.effects, [.persistRail(collapsed: true)])
        let expanded = step(collapsed.state, .toggleRail)
        XCTAssertFalse(expanded.state.railCollapsed)
        XCTAssertEqual(expanded.effects, [.persistRail(collapsed: false)])
    }

    func testTogglingTheRailLeavesTheStackAlone() {
        let next = step(pushed, .toggleRail)
        XCTAssertEqual(next.state.path, pushed.path)
        XCTAssertEqual(next.state.destination, .settings)
    }

    func testTheMenuBarShowsADestinationAndBringsTheWindowForward() {
        let next = step(pushed, .external(.showDestination(.home)))
        XCTAssertEqual(next.state.destination, .home)
        XCTAssertEqual(next.state.path, [])
        XCTAssertEqual(next.state.paths[.settings], pushed.path, "NAV-MAC-3 preserves other tab stacks")
        XCTAssertEqual(next.effects, [.activateWindow])
    }

    func testTheMenuBarShowsAPageOnTheDestinationItLivesIn() {
        let next = step(root, .external(.showPage(.diagnostics)))
        XCTAssertEqual(next.state.destination, .settings)
        XCTAssertEqual(next.state.path, [.diagnostics])
        XCTAssertEqual(next.effects, [.activateWindow])
    }

    func testEveryPushedPageLivesUnderSettings() {
        let pages: [Page] = [.diagnostics, .inspector(slotId: "pad"), .crashReport, .licenses]
        XCTAssertEqual(pages.map(homeDestination), [.settings, .settings, .settings, .settings])
    }

    func testPcDetailIsPushedOntoConnectionsAndShownThereFromOutside() {
        let onConnections = step(root, .select(.connections)).state
        let pushedSat = step(onConnections, .push(.pcDetail(connectionId: "mid:den"))).state
        XCTAssertEqual(pushedSat.destination, .connections)
        XCTAssertEqual(pushedSat.path, [.pcDetail(connectionId: "mid:den")])
        XCTAssertEqual(homeDestination(of: .pcDetail(connectionId: "moonlight:10.0.0.5")), .connections)
        let shownMoon = step(root, .external(.showPage(.pcDetail(connectionId: "moonlight:10.0.0.5"))))
        XCTAssertEqual(shownMoon.state.destination, .connections)
        XCTAssertEqual(shownMoon.state.path, [.pcDetail(connectionId: "moonlight:10.0.0.5")])
        XCTAssertEqual(shownMoon.effects, [.activateWindow])
    }

    func testUnifiedControllerIsPushedOntoThePageThatAskedAndLivesUnderControllers() {
        let onHome = root
        let editing = step(onHome, .push(.controller(slotId: "pad"))).state
        XCTAssertEqual(editing.destination, .home)
        XCTAssertEqual(editing.path, [.controller(slotId: "pad")])
        XCTAssertEqual(homeDestination(of: .controller(slotId: "pad")), .controllers)
        let shown = step(onHome, .external(.showPage(.controller(slotId: "pad"))))
        XCTAssertEqual(shown.state.destination, .controllers)
    }

    func testRebindSlotIdUpdatesPathInPlaceAndPreservesLeaveGuard() {
        var editing = NavigationState(destination: .home, path: [.controller(slotId: "gc:switch-1")])
        editing = step(editing, .guardLeave(true)).state
        let rebound = step(editing, .rebindSlotId(from: "gc:switch-1", to: "hid:057e:2009")).state
        XCTAssertEqual(rebound.path, [.controller(slotId: "hid:057e:2009")])
        XCTAssertTrue(rebound.leaveGuarded)
    }

    func testDeadZonesIsPushedOntoControllersAndShownThereFromOutside() {
        let onControllers = step(root, .select(.controllers)).state
        let tuning = step(onControllers, .push(.deadZones(slotId: "pad"))).state
        XCTAssertEqual(tuning.path, [.deadZones(slotId: "pad")])
        XCTAssertEqual(homeDestination(of: .deadZones(slotId: "pad")), .controllers)
        let shown = step(root, .external(.showPage(.deadZones(slotId: "pad"))))
        XCTAssertEqual(shown.state.destination, .controllers)
        XCTAssertEqual(shown.state.path, [.deadZones(slotId: "pad")])
    }

    func testTheControllerSupportPagesArePushedWhereTheyWereAskedForAndLiveOnControllers() {
        let onDiagnostics = NavigationState(destination: .settings, path: [.diagnostics])
        let capture = step(onDiagnostics, .push(.helpSupport(deviceKey: "057e:2019"))).state
        XCTAssertEqual(capture.destination, .settings)
        XCTAssertEqual(capture.path, [.diagnostics, .helpSupport(deviceKey: "057e:2019")])
        XCTAssertEqual(homeDestination(of: .helpSupport(deviceKey: "057e:2019")), .controllers)
        XCTAssertEqual(homeDestination(of: .checkButtons(slotId: "pad")), .controllers)
    }

    func testADirtyBindingHoldsTheRailUntilThePageAnswers() {
        var editing = NavigationState(destination: .controllers, path: [.controller(slotId: "pad")])
        editing = step(editing, .guardLeave(true)).state
        let held = step(editing, .select(.connections)).state
        XCTAssertEqual(held.pendingLeaveGuard, .select(.connections))
        XCTAssertEqual(held.path, [.controller(slotId: "pad")], "the page stays while it asks")
        XCTAssertEqual(step(held, .leaveGuard(.stay)).state.path, [.controller(slotId: "pad")])
        let left = step(held, .leaveGuard(.leave)).state
        XCTAssertEqual(left.destination, .connections)
        XCTAssertEqual(left.path, [])
    }

    func testAnAnswerWithNothingHeldChangesNothing() {
        XCTAssertEqual(step(pushed, .leaveGuard(.leave)), NavigationStep(state: pushed, effects: []))
        XCTAssertEqual(step(pushed, .leaveGuard(.stay)), NavigationStep(state: pushed, effects: []))
    }

    // MARK: - The welcome and the setup walk

    private var firstRun: NavigationState {
        NavigationState(showingWelcome: true)
    }

    func testSkippingTheWelcomeLandsOnHomeAndRemembersIt() {
        let next = step(firstRun, .welcome(.skip))
        XCTAssertEqual(next.state, root)
        XCTAssertEqual(next.effects, [.markWelcomeComplete])
    }

    func testFinishingTheWelcomeRemembersItAndOpensSetup() {
        let next = step(firstRun, .welcome(.finish))
        XCTAssertFalse(next.state.showingWelcome)
        XCTAssertEqual(next.state.destination, .home)
        XCTAssertEqual(next.state.path, [.setup(seedSlotId: nil)])
        XCTAssertEqual(next.effects, [.markWelcomeComplete])
    }

    func testAWelcomeAnswerWithNoWelcomeUpChangesNothing() {
        XCTAssertEqual(step(pushed, .welcome(.finish)), NavigationStep(state: pushed, effects: []))
        XCTAssertEqual(step(pushed, .welcome(.skip)), NavigationStep(state: pushed, effects: []))
    }

    func testOpeningSetupSelectsHomeFirstThenPushesTheWalk() {
        let next = step(pushed, .openSetup(seedSlotId: "pad"))
        XCTAssertEqual(next.state.destination, .home, "the walk's result is a Home row")
        XCTAssertEqual(next.state.path, [.setup(seedSlotId: "pad")])
        XCTAssertEqual(next.effects, [])
        XCTAssertEqual(homeDestination(of: .setup(seedSlotId: nil)), .home)
    }

    func testOpeningSetupAsksAGuardedPageFirst() {
        let held = step(guardedPage, .openSetup(seedSlotId: nil)).state
        XCTAssertEqual(held.pendingLeaveGuard, .openSetup(seedSlotId: nil))
        XCTAssertEqual(held.path, guardedPage.path)
        let left = step(held, .leaveGuard(.leave)).state
        XCTAssertEqual(left.path, [.setup(seedSlotId: nil)])
    }

    func testTheWalkPastItsFirstPageHoldsTheRail() {
        let walking = step(step(root, .openSetup(seedSlotId: nil)).state, .guardLeave(true)).state
        let held = step(walking, .select(.settings)).state
        XCTAssertEqual(held.pendingLeaveGuard, .select(.settings), "Leave setup? is asked first")
        XCTAssertEqual(held.path, [.setup(seedSlotId: nil)])
        XCTAssertEqual(step(held, .leaveGuard(.stay)).state.path, [.setup(seedSlotId: nil)])
    }

    func testAWalkThatAppliedLandsOnHomeAndRemembersTheWelcome() {
        let walking = step(step(root, .openSetup(seedSlotId: nil)).state, .guardLeave(true)).state
        let ended = step(walking, .setupEnded(.applied))
        XCTAssertEqual(ended.state, root, "the guard goes with the walk")
        XCTAssertEqual(ended.effects, [.markWelcomeComplete])
    }

    func testAWalkLeftFromABlockerLandsOnHomeWithoutAsking() {
        let walking = step(step(root, .openSetup(seedSlotId: nil)).state, .guardLeave(true)).state
        let ended = step(walking, .setupEnded(.exited))
        XCTAssertEqual(ended.state, root)
        XCTAssertEqual(ended.effects, [])
    }

    func testPairingOverlayNeverForcesNavigationAwayFromCurrentPage() {
        XCTAssertEqual(step(pushed, .pairingCardOpened), NavigationStep(state: pushed, effects: []))
        let onPcDetail = NavigationState(destination: .connections, path: [.pcDetail(connectionId: "mid:desk")])
        XCTAssertEqual(step(onPcDetail, .pairingCardOpened), NavigationStep(state: onPcDetail, effects: []))
        let walking = step(root, .openSetup(seedSlotId: nil)).state
        XCTAssertEqual(step(walking, .pairingCardOpened), NavigationStep(state: walking, effects: []))
    }

    func testMoonlightPinOverlayNeverForcesNavigationAwayFromCurrentPage() {
        XCTAssertEqual(step(root, .moonlightPinOpened), NavigationStep(state: root, effects: []))
        let onConnections = step(root, .select(.connections)).state
        XCTAssertEqual(step(onConnections, .moonlightPinOpened), NavigationStep(state: onConnections, effects: []))
        let walking = step(step(root, .openSetup(seedSlotId: nil)).state, .guardLeave(true)).state
        XCTAssertEqual(step(walking, .moonlightPinOpened), NavigationStep(state: walking, effects: []))
    }

    func testHelpIsPushedOntoSettings() {
        XCTAssertEqual(homeDestination(of: .help), .settings)
        let shown = step(root, .external(.showPage(.help)))
        XCTAssertEqual(shown.state.path, [.help])
    }

    // MARK: - The leave guard

    func testAPageArmsAndReleasesItsGuard() {
        let armed = step(pushed, .guardLeave(true))
        XCTAssertTrue(armed.state.leaveGuarded)
        XCTAssertEqual(armed.effects, [])
        XCTAssertFalse(step(armed.state, .guardLeave(false)).state.leaveGuarded)
    }

    func testAGuardHoldsEveryMoveThatTakesThePageOffScreen() {
        let moves: [(NavigationEvent, NavigationMove)] = [
            (.select(.home), .select(.home)),
            (.pop, .pop),
            (.popToRoot, .popToRoot),
            (.external(.showDestination(.connections)), .external(.showDestination(.connections))),
            (.external(.showPage(.licenses)), .external(.showPage(.licenses)))
        ]
        for (event, move) in moves {
            let held = step(guardedPage, event)
            XCTAssertEqual(held.state.path, guardedPage.path, "\(event) waits for the page")
            XCTAssertEqual(held.state.destination, .settings, "\(event) waits for the page")
            XCTAssertEqual(held.state.pendingLeaveGuard, move)
        }
    }

    func testAHeldRequestFromTheMenuBarStillBringsTheWindowForward() {
        XCTAssertEqual(step(guardedPage, .external(.showDestination(.home))).effects, [.activateWindow])
        XCTAssertEqual(step(guardedPage, .select(.home)).effects, [])
    }

    func testStayingDropsTheHeldMoveAndKeepsTheGuard() {
        let held = step(guardedPage, .select(.home)).state
        let stayed = step(held, .leaveGuard(.stay)).state
        XCTAssertNil(stayed.pendingLeaveGuard)
        XCTAssertTrue(stayed.leaveGuarded)
        XCTAssertEqual(stayed.path, guardedPage.path)
    }

    func testLeavingRunsTheHeldMoveAndReleasesTheGuard() {
        let held = step(guardedPage, .select(.home)).state
        let left = step(held, .leaveGuard(.leave)).state
        XCTAssertEqual(left, NavigationState())
    }

    func testLeavingOnAHeldPopPopsOnePage() {
        let held = step(guardedPage, .pop).state
        let left = step(held, .leaveGuard(.leave)).state
        XCTAssertEqual(left.path, [.diagnostics])
        XCTAssertFalse(left.leaveGuarded)
    }

    func testReleasingTheGuardDropsWhatItHeld() {
        let held = step(guardedPage, .popToRoot).state
        let released = step(held, .guardLeave(false)).state
        XCTAssertNil(released.pendingLeaveGuard)
        XCTAssertEqual(released.path, guardedPage.path)
    }

    func testAGuardDoesNotStopThePageFromPushingOrTheRailFromCollapsing() {
        let next = step(guardedPage, .push(.crashReport))
        XCTAssertEqual(next.state.path.last, .crashReport)
        XCTAssertFalse(next.state.leaveGuarded, "the guard belonged to the page now covered")
        XCTAssertTrue(step(guardedPage, .toggleRail).state.railCollapsed)
    }
}

private extension NavigationMachineTests {
    var pushed: NavigationState {
        NavigationState(destination: .settings, path: [.diagnostics, .inspector(slotId: "pad")])
    }

    var guardedPage: NavigationState {
        var state = pushed
        state.leaveGuarded = true
        return state
    }

    func step(_ state: NavigationState, _ event: NavigationEvent) -> NavigationStep {
        reduceNavigation(state, event)
    }
}

final class D88NavigationRebindTests: XCTestCase {

    func testRebindConnectionIdKeepsPcDetailAndEditBindingPreselectionAlive() {
        let initial = NavigationState(
            destination: .connections,
            path: [
                .pcDetail(connectionId: "wifi:192.0.2.10:9876"),
                .editBinding(slotId: "pad-1", preselectedConnectionId: "wifi:192.0.2.10:9876")
            ]
        )
        let migrated = reduceNavigation(
            initial,
            .rebindConnectionId(from: "wifi:192.0.2.10:9876", to: "wifi:10.0.0.9:9876")
        )
        XCTAssertEqual(
            migrated.state.path,
            [
                .pcDetail(connectionId: "wifi:10.0.0.9:9876"),
                .editBinding(slotId: "pad-1", preselectedConnectionId: "wifi:10.0.0.9:9876")
            ]
        )
    }

    func testRebindSlotIdPreservesEditBindingPreselection() {
        let initial = NavigationState(
            destination: .connections,
            path: [
                .pcDetail(connectionId: "mid:den"),
                .editBinding(slotId: "gc:pad-1", preselectedConnectionId: "mid:den")
            ]
        )
        let rebound = reduceNavigation(initial, .rebindSlotId(from: "gc:pad-1", to: "hid:054c:0ce6"))
        XCTAssertEqual(
            rebound.state.path,
            [
                .pcDetail(connectionId: "mid:den"),
                .editBinding(slotId: "hid:054c:0ce6", preselectedConnectionId: "mid:den")
            ]
        )
    }

    func testPerDestinationPathsPreservedAcrossSidebarSwitchesAndPrunedOnRemoval() {
        var nav = NavigationState(destination: .connections, path: [.pcDetail(connectionId: "mid:den")])
        nav = reduceNavigation(nav, .select(.controllers)).state
        XCTAssertEqual(nav.destination, .controllers)
        XCTAssertEqual(nav.path, [])
        nav = reduceNavigation(nav, .push(.controller(slotId: "pad-1"))).state
        nav = reduceNavigation(nav, .select(.connections)).state
        XCTAssertEqual(nav.path, [.pcDetail(connectionId: "mid:den")], "NAV-MAC-3 restores Connections stack")

        nav = reduceNavigation(nav, .pruneMissingConnections(validConnectionIds: [])).state
        XCTAssertEqual(nav.path, [], "NAV-MAC-5 prunes forgotten PC detail pages")
        nav = reduceNavigation(nav, .select(.controllers)).state
        nav = reduceNavigation(nav, .pruneMissingControllers(validSlotIds: [])).state
        XCTAssertEqual(nav.path, [], "NAV-MAC-5 prunes removed controller pages")
    }

    func testDirtySlotGuardSurvivesPushToControllerDeduplicatesPingPongAndRestoresOnPop() {
        var nav = NavigationState(destination: .home, path: [.editBinding(slotId: "pad-1")])
        nav = reduceNavigation(nav, .guardLeave(true)).state
        nav = reduceNavigation(nav, .push(.controller(slotId: "pad-1"))).state
        XCTAssertEqual(nav.path, [.editBinding(slotId: "pad-1"), .controller(slotId: "pad-1")])
        XCTAssertEqual(nav.dirtySlotId, "pad-1", "NAV-MAC-4 retains dirty slot across controller detour")

        // Ping-pong push back to editBinding pops back to existing page instead of stacking infinitely.
        nav = reduceNavigation(nav, .push(.editBinding(slotId: "pad-1"))).state
        XCTAssertEqual(nav.path, [.editBinding(slotId: "pad-1")])
        XCTAssertTrue(nav.leaveGuarded, "NAV-MAC-4 restores leave guard when returning to dirty editBinding")
    }

    func testSetupReturnsToCallerAndOpenAppLibraryBuildsSyntheticPcDetailParent() {
        let onSettings = NavigationState(destination: .settings)
        let setup = reduceNavigation(onSettings, .openSetup(seedSlotId: nil)).state
        XCTAssertEqual(setup.destination, .home)
        XCTAssertEqual(setup.setupReturnDestination, .settings)
        let exited = reduceNavigation(setup, .setupEnded(.exited)).state
        XCTAssertEqual(exited.destination, .settings, "NAV-MAC-6 returns Exit to caller destination")

        let lib = reduceNavigation(NavigationState(destination: .home), .openAppLibrary(connectionId: "mid:den")).state
        XCTAssertEqual(lib.destination, .connections)
        XCTAssertEqual(
            lib.path,
            [.pcDetail(connectionId: "mid:den", scrollToScreen: false), .appLibrary(connectionId: "mid:den")],
            "NAV-MAC-10 inserts synthetic pcDetail parent for App Library"
        )
        let popped = reduceNavigation(lib, .popToDepth(1)).state
        XCTAssertEqual(popped.path, [.pcDetail(connectionId: "mid:den", scrollToScreen: false)], "NAV-MAC-11 atomic popToDepth")
    }
}
