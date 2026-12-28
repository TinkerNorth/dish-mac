// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import Foundation
import SwiftUI

/// A rail destination: the root of the content column (4 places, D-63).
enum Destination: String, CaseIterable, Hashable {
    case home
    case controllers
    case connections
    case settings
}

/// A page pushed onto a destination's stack.
enum Page: Hashable {
    case diagnostics
    case inspector(slotId: String)
    case crashReport
    case licenses
    /// Hardware controller settings detail (100% immediate apply, D-88).
    case controller(slotId: String)
    /// Dedicated binding draft editor (strictly Draft + Bind/Apply/Unbind, D-88).
    case editBinding(slotId: String, preselectedConnectionId: String? = nil)
    /// Unified Satellite + Moonlight PC detail page (D-70, D-91).
    case pcDetail(connectionId: String, scrollToScreen: Bool = false)
    /// Full searchable box-art App Library grid for a PC (D-99, D-101, zero `.sheet(`).
    case appLibrary(connectionId: String)
    case deadZones(slotId: String)
    /// The setup walk, pre-answered with a pad or not.
    case setup(seedSlotId: String?)
    case help
    /// "Check the buttons" for a generic pad, from its card.
    case checkButtons(slotId: String)
    /// "Help support this controller", over a device key `SupportTarget` reads.
    case helpSupport(deviceKey: String)
    /// "Report a problem" and "Ask a question", opened on a category.
    case supportReport(category: SupportReportCategory)
    /// Support Dish pushed from Settings › About and Support Dish (D-63, D-72).
    case support
}

/// Where a page lives when something outside the window asks for it.
func homeDestination(of page: Page) -> Destination {
    switch page {
    case .diagnostics, .inspector, .crashReport, .licenses, .help, .supportReport, .support: .settings
    case .pcDetail, .appLibrary: .connections
    case .setup, .editBinding: .home
    case .controller, .deadZones, .checkButtons, .helpSupport: .controllers
    }
}

/// A navigation that replaces or unwinds the stack: the moves a page's leave
/// guard gets first refusal of.
enum NavigationMove: Equatable {
    case select(Destination)
    case pop
    case popToRoot
    case external(ExternalRequest)
    /// Home is selected, then the walk is pushed onto it.
    case openSetup(seedSlotId: String?)
}

/// What the menu-bar item or menu bar asks of the window.
enum ExternalRequest: Equatable {
    case showDestination(Destination)
    case showPage(Page)
}

enum LeaveAnswer: Equatable {
    case stay
    case leave
}

/// How the welcome was left: both are completions, and Finish runs setup.
enum WelcomeExit: Equatable {
    case skip
    case finish
}

/// How the setup walk was left from inside: its apply landed, or a blocker's Exit.
enum SetupEnding: Equatable {
    case applied
    case exited
}

enum NavigationEvent: Equatable {
    case select(Destination)
    case push(Page)
    case pop
    case popToRoot
    case toggleRail
    /// Window width or active card width changed; drives D-65 reactive rail collapse.
    case windowMetricsChanged(windowWidth: CGFloat, cardWidth: CGFloat)
    /// The page on screen arms or releases its leave guard.
    case guardLeave(Bool)
    /// The answer to the guard's question about the held move.
    case leaveGuard(LeaveAnswer)
    case external(ExternalRequest)
    /// The rail's Set up action, Settings, Help, Home's invitations and a pad's Bind.
    case openSetup(seedSlotId: String?)
    case welcome(WelcomeExit)
    case setupEnded(SetupEnding)
    /// A satellite's pairing card opened, on the walk or on Connections.
    case pairingCardOpened
    /// A Moonlight host minted a PIN: inline in Setup, or on Connections elsewhere.
    case moonlightPinOpened
    /// Twin-slot swap migrated a visible controller's slot ID on the stack.
    case rebindSlotId(from: String, to: String)
    /// Address edit migrated a visible PC's stable connection ID on the stack.
    case rebindConnectionId(from: String, to: String)
}

enum NavigationEffect: Equatable {
    case persistRail(collapsed: Bool)
    case activateWindow
    case markWelcomeComplete
}

/// Monotonic reactive rail auto-collapse formula (D-65, D-80 Law 1):
/// `windowWidth - railExpanded - 1 - 2 * pagePad - scrollbar < max(2 * cardWidth + cardGap, 640)`.
/// At 1.0x (`cardWidth = 340`, `cardGap = 12`), this yields `>= 993 pt` so widening the window
/// never drops card grids backwards from 2 columns to 1.
func railAutoCollapseNeeded(
    windowWidth: CGFloat,
    cardWidth: CGFloat = DishSize.desktopCardWidth,
    cardGap: CGFloat = DishSpace.cardGap,
    railExpanded: CGFloat = DishSize.railExpanded,
    pagePad: CGFloat = DishSpace.page,
    scrollbar: CGFloat = 16
) -> Bool {
    guard windowWidth > 0 else { return false }
    let remaining = windowWidth - railExpanded - 1 - 2 * pagePad - scrollbar
    return remaining < max(2 * cardWidth + cardGap, DishSize.windowMinWidth)
}

struct NavigationState: Equatable {
    var destination = Destination.home
    var path: [Page] = []
    /// User's manually persisted collapse preference.
    var railPinnedCollapsed = false
    /// Automatic collapse forced by narrow window width (D-65).
    var railAutoCollapsed = false
    /// The page on screen asks before the stack is replaced or unwound.
    var leaveGuarded = false
    /// The move the guard is holding until the page answers.
    var pendingLeaveGuard: NavigationMove?
    /// The first-run welcome covers the shell until it is skipped or finished.
    var showingWelcome = false

    /// Effective rail collapse state: collapsed if either pinned or auto-collapsed.
    var railCollapsed: Bool {
        get { railPinnedCollapsed || railAutoCollapsed }
        set { railPinnedCollapsed = newValue }
    }

    init(
        destination: Destination = .home,
        path: [Page] = [],
        railCollapsed: Bool = false,
        railAutoCollapsed: Bool = false,
        leaveGuarded: Bool = false,
        pendingLeaveGuard: NavigationMove? = nil,
        showingWelcome: Bool = false
    ) {
        self.destination = destination
        self.path = path
        railPinnedCollapsed = railCollapsed
        self.railAutoCollapsed = railAutoCollapsed
        self.leaveGuarded = leaveGuarded
        self.pendingLeaveGuard = pendingLeaveGuard
        self.showingWelcome = showingWelcome
    }
}

struct NavigationStep: Equatable {
    let state: NavigationState
    let effects: [NavigationEffect]
}

/// The shell's one navigation rule: a rail selection replaces the stack, a
/// page pushes onto it, a guarded page gets first refusal of any move that
/// would take it off screen, and the welcome covers it all on a first run.
func reduceNavigation(_ state: NavigationState, _ event: NavigationEvent) -> NavigationStep {
    switch event {
    case let .select(destination): guarded(state, .select(destination))
    case let .push(page): pushed(state, page)
    case .pop: guarded(state, .pop)
    case .popToRoot: guarded(state, .popToRoot)
    case .toggleRail: toggledRail(state)
    case let .windowMetricsChanged(windowWidth, cardWidth):
        windowMetricsUpdated(state, windowWidth: windowWidth, cardWidth: cardWidth)
    case let .guardLeave(armed): guardChanged(state, armed: armed)
    case let .leaveGuard(answer): answered(state, answer)
    case let .external(request): guarded(state, .external(request))
    case let .openSetup(seed): guarded(state, .openSetup(seedSlotId: seed))
    case let .welcome(exit): welcomeLeft(state, exit)
    case let .setupEnded(ending): setupLeft(state, ending)
    case .pairingCardOpened: pairingShown(state)
    case .moonlightPinOpened: moonlightPinShown(state)
    case let .rebindSlotId(from, to): rebindSlotId(state, from: from, to: to)
    case let .rebindConnectionId(from, to): rebindConnectionId(state, from: from, to: to)
    }
}

private func rebindSlotId(_ state: NavigationState, from oldId: String, to newId: String) -> NavigationStep {
    guard oldId != newId else { return NavigationStep(state: state, effects: []) }
    var changed = false
    let rebound = state.path.map { page -> Page in
        switch page {
        case .controller(oldId):
            changed = true
            return .controller(slotId: newId)
        case let .editBinding(slotId: currentId, preselectedConnectionId: preselected) where currentId == oldId:
            changed = true
            return .editBinding(slotId: newId, preselectedConnectionId: preselected)
        case .deadZones(oldId):
            changed = true
            return .deadZones(slotId: newId)
        case .inspector(oldId):
            changed = true
            return .inspector(slotId: newId)
        case .checkButtons(oldId):
            changed = true
            return .checkButtons(slotId: newId)
        default:
            return page
        }
    }
    guard changed else { return NavigationStep(state: state, effects: []) }
    var next = state
    next.path = rebound
    return NavigationStep(state: next, effects: [])
}

private func rebindConnectionId(_ state: NavigationState, from oldId: String, to newId: String) -> NavigationStep {
    guard oldId != newId else { return NavigationStep(state: state, effects: []) }
    var changed = false
    let rebound = state.path.map { page -> Page in
        switch page {
        case let .pcDetail(currentId, scrollToScreen) where currentId == oldId:
            changed = true
            return .pcDetail(connectionId: newId, scrollToScreen: scrollToScreen)
        case let .appLibrary(currentId) where currentId == oldId:
            changed = true
            return .appLibrary(connectionId: newId)
        case let .editBinding(slotId: slotId, preselectedConnectionId: currentPcId) where currentPcId == oldId:
            changed = true
            return .editBinding(slotId: slotId, preselectedConnectionId: newId)
        default:
            return page
        }
    }
    guard changed else { return NavigationStep(state: state, effects: []) }
    var next = state
    next.path = rebound
    return NavigationStep(state: next, effects: [])
}

private func guarded(_ state: NavigationState, _ move: NavigationMove) -> NavigationStep {
    guard state.leaveGuarded else { return applied(state, move) }
    var held = state
    held.pendingLeaveGuard = move
    return NavigationStep(state: held, effects: activation(for: move))
}

/// The move itself, the guard released: the page that armed it is gone.
private func applied(_ state: NavigationState, _ move: NavigationMove) -> NavigationStep {
    var next = state
    next.leaveGuarded = false
    next.pendingLeaveGuard = nil
    switch move {
    case let .select(destination):
        next.destination = destination
        next.path = []
    case .pop:
        next.path = Array(state.path.dropLast())
    case .popToRoot:
        next.path = []
    case let .external(.showDestination(destination)):
        next.destination = destination
        next.path = []
    case let .external(.showPage(page)):
        next.destination = homeDestination(of: page)
        next.path = [page]
    case let .openSetup(seed):
        next.destination = .home
        next.path = [.setup(seedSlotId: seed)]
    }
    return NavigationStep(state: next, effects: activation(for: move))
}

/// A request from outside the window brings the window forward, even while
/// a guard holds it, so the guard's question is seen.
private func activation(for move: NavigationMove) -> [NavigationEffect] {
    switch move {
    case .external: [.activateWindow]
    case .select, .pop, .popToRoot, .openSetup: []
    }
}

private func pushed(_ state: NavigationState, _ page: Page) -> NavigationStep {
    var next = state
    next.path.append(page)
    next.leaveGuarded = false
    next.pendingLeaveGuard = nil
    return NavigationStep(state: next, effects: [])
}

private func toggledRail(_ state: NavigationState) -> NavigationStep {
    // When auto-collapsed by narrow width, manual expand cannot overflow (D-65).
    guard !state.railAutoCollapsed else { return NavigationStep(state: state, effects: []) }
    var next = state
    next.railPinnedCollapsed.toggle()
    return NavigationStep(state: next, effects: [.persistRail(collapsed: next.railPinnedCollapsed)])
}

private func windowMetricsUpdated(_ state: NavigationState, windowWidth: CGFloat, cardWidth: CGFloat) -> NavigationStep {
    let shouldAutoCollapse = railAutoCollapseNeeded(windowWidth: windowWidth, cardWidth: cardWidth)
    guard shouldAutoCollapse != state.railAutoCollapsed else { return NavigationStep(state: state, effects: []) }
    var next = state
    next.railAutoCollapsed = shouldAutoCollapse
    return NavigationStep(state: next, effects: [])
}

private func guardChanged(_ state: NavigationState, armed: Bool) -> NavigationStep {
    var next = state
    next.leaveGuarded = armed
    if !armed {
        next.pendingLeaveGuard = nil
    }
    return NavigationStep(state: next, effects: [])
}

private func answered(_ state: NavigationState, _ answer: LeaveAnswer) -> NavigationStep {
    guard let move = state.pendingLeaveGuard else { return NavigationStep(state: state, effects: []) }
    switch answer {
    case .stay:
        var next = state
        next.pendingLeaveGuard = nil
        return NavigationStep(state: next, effects: [])
    case .leave:
        return applied(state, move)
    }
}

/// Skip and Finish both complete the welcome, or it would show on every
/// launch; Finish goes on into the walk.
private func welcomeLeft(_ state: NavigationState, _ exit: WelcomeExit) -> NavigationStep {
    guard state.showingWelcome else { return NavigationStep(state: state, effects: []) }
    var next = state
    next.showingWelcome = false
    switch exit {
    case .skip:
        return NavigationStep(state: next, effects: [.markWelcomeComplete])
    case .finish:
        let walk = applied(next, .openSetup(seedSlotId: nil))
        return NavigationStep(state: walk.state, effects: [.markWelcomeComplete] + walk.effects)
    }
}

/// The walk ends on Home's root with its guard released; a landed apply
/// also completes the welcome.
private func setupLeft(_ state: NavigationState, _ ending: SetupEnding) -> NavigationStep {
    let home = applied(state, .select(.home))
    switch ending {
    case .applied: return NavigationStep(state: home.state, effects: [.markWelcomeComplete])
    case .exited: return home
    }
}

/// The shell renders one pairing overlay over whichever page the user is on
/// (and Setup draws it inline), so opening a pairing card never jumps pages.
private func pairingShown(_ state: NavigationState) -> NavigationStep {
    NavigationStep(state: state, effects: [])
}

/// The shell renders one Moonlight PIN overlay over whichever page the user is
/// on (and Setup draws it inline), so minting a PIN never jumps pages.
private func moonlightPinShown(_ state: NavigationState) -> NavigationStep {
    NavigationStep(state: state, effects: [])
}
