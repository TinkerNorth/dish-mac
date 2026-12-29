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
    case popToDepth(Int)
    case popToRoot
    case external(ExternalRequest)
    /// Home is selected, then the walk is pushed onto it.
    case openSetup(seedSlotId: String?)
    /// Opens a PC's App Library under Connections with a synthetic `pcDetail` parent (`NAV-MAC-10`).
    case openAppLibrary(connectionId: String)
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
    /// Multi-pop sync from SwiftUI `NavigationStack` (`NAV-MAC-11`).
    case popToDepth(Int)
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
    /// Opens a PC's App Library with synthetic `pcDetail` parent so Back returns to PC detail (`NAV-MAC-10`).
    case openAppLibrary(connectionId: String)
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
    /// Auto-prune pages for controllers that were forgotten or removed (`NAV-MAC-5`).
    case pruneMissingControllers(validSlotIds: Set<String>)
    /// Auto-prune pages for PCs that were forgotten (`NAV-MAC-5`).
    case pruneMissingConnections(validConnectionIds: Set<String>)
}

enum NavigationEffect: Equatable {
    case persistRail(collapsed: Bool)
    case activateWindow
    case markWelcomeComplete
}

/// Monotonic reactive rail auto-collapse formula (D-65, D-80 Law 1):
/// `windowWidth - railExpanded - 1 - 2 * pagePad - scrollbar < max(2 * cardWidth + cardGap, 640)`.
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
    /// Per-destination navigation stacks preserved across sidebar switches (`NAV-MAC-3`).
    var paths: [Destination: [Page]] = [:]
    /// User's manually persisted collapse preference.
    var railPinnedCollapsed = false
    /// Automatic collapse forced by narrow window width (D-65).
    var railAutoCollapsed = false
    /// The page on screen asks before the stack is replaced or unwound.
    var leaveGuarded = false
    /// Slot ID whose dirty binding guard survives pushing `.controller(slotId:)` (`NAV-MAC-4`).
    var dirtySlotId: String?
    /// Caller destination recorded when opening Setup so Exit returns cleanly (`NAV-MAC-6`).
    var setupReturnDestination: Destination?
    /// The move the guard is holding until the page answers.
    var pendingLeaveGuard: NavigationMove?
    /// The first-run welcome covers the shell until it is skipped or finished.
    var showingWelcome = false

    /// Active destination's pushed pages.
    var path: [Page] {
        get { paths[destination] ?? [] }
        set {
            if newValue.isEmpty {
                paths.removeValue(forKey: destination)
            } else {
                paths[destination] = newValue
            }
        }
    }

    /// Effective rail collapse state: collapsed if either pinned or auto-collapsed.
    var railCollapsed: Bool {
        get { railPinnedCollapsed || railAutoCollapsed }
        set { railPinnedCollapsed = newValue }
    }

    init(
        destination: Destination = .home,
        path: [Page] = [],
        paths: [Destination: [Page]]? = nil,
        railCollapsed: Bool = false,
        railAutoCollapsed: Bool = false,
        leaveGuarded: Bool = false,
        pendingLeaveGuard: NavigationMove? = nil,
        showingWelcome: Bool = false
    ) {
        self.destination = destination
        if let paths {
            self.paths = paths.filter { !$0.value.isEmpty }
        } else if !path.isEmpty {
            self.paths = [destination: path]
        }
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

/// The shell's navigation reducer: preserves per-destination stacks (`NAV-MAC-3`),
/// deduplicates ping-pong pushes & keeps dirty binding guards (`NAV-MAC-4`),
/// prunes removed entities (`NAV-MAC-5`), returns Setup to its caller (`NAV-MAC-6`),
/// builds synthetic `PcDetail -> AppLibrary` parent chains (`NAV-MAC-10`), and
/// reconciles multi-pops atomically (`NAV-MAC-11`).
func reduceNavigation(_ state: NavigationState, _ event: NavigationEvent) -> NavigationStep {
    switch event {
    case let .select(destination): NavigationReducerHelpers.guarded(state, .select(destination))
    case let .push(page): NavigationReducerHelpers.pushed(state, page)
    case .pop: NavigationReducerHelpers.guarded(state, .pop)
    case let .popToDepth(depth): NavigationReducerHelpers.guarded(state, .popToDepth(depth))
    case .popToRoot: NavigationReducerHelpers.guarded(state, .popToRoot)
    case .toggleRail: NavigationReducerHelpers.toggledRail(state)
    case let .windowMetricsChanged(windowWidth, cardWidth):
        NavigationReducerHelpers.windowMetricsUpdated(state, windowWidth: windowWidth, cardWidth: cardWidth)
    case let .guardLeave(armed): NavigationReducerHelpers.guardChanged(state, armed: armed)
    case let .leaveGuard(answer): NavigationReducerHelpers.answered(state, answer)
    case let .external(request): NavigationReducerHelpers.guarded(state, .external(request))
    case let .openSetup(seed): NavigationReducerHelpers.guarded(state, .openSetup(seedSlotId: seed))
    case let .openAppLibrary(cid): NavigationReducerHelpers.guarded(state, .openAppLibrary(connectionId: cid))
    case let .welcome(exit): NavigationReducerHelpers.welcomeLeft(state, exit)
    case let .setupEnded(ending): NavigationReducerHelpers.setupLeft(state, ending)
    case .pairingCardOpened, .moonlightPinOpened: NavigationStep(state: state, effects: [])
    case let .rebindSlotId(from, to): NavigationReducerHelpers.rebindSlotId(state, from: from, to: to)
    case let .rebindConnectionId(from, to): NavigationReducerHelpers.rebindConnectionId(state, from: from, to: to)
    case let .pruneMissingControllers(validIds): NavigationReducerHelpers.pruneControllers(state, validSlotIds: validIds)
    case let .pruneMissingConnections(validIds): NavigationReducerHelpers.pruneConnections(state, validConnectionIds: validIds)
    }
}
