// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Foundation

/// Pure navigation transition helpers for `reduceNavigation` (`NAV-MAC-3..11`).
enum NavigationReducerHelpers {

    static func rebindSlotId(_ state: NavigationState, from oldId: String, to newId: String) -> NavigationStep {
        guard oldId != newId else { return NavigationStep(state: state, effects: []) }
        var changed = false
        var nextPaths: [Destination: [Page]] = [:]
        for (dest, pages) in state.paths {
            nextPaths[dest] = pages.map { page in
                mapReboundSlot(page, from: oldId, to: newId, changed: &changed)
            }
        }
        var next = state
        if next.dirtySlotId == oldId {
            next.dirtySlotId = newId
            changed = true
        }
        guard changed else { return NavigationStep(state: state, effects: []) }
        next.paths = nextPaths
        return NavigationStep(state: next, effects: [])
    }

    static func rebindConnectionId(_ state: NavigationState, from oldId: String, to newId: String) -> NavigationStep {
        guard oldId != newId else { return NavigationStep(state: state, effects: []) }
        var changed = false
        var nextPaths: [Destination: [Page]] = [:]
        for (dest, pages) in state.paths {
            nextPaths[dest] = pages.map { page in
                mapReboundConnection(page, from: oldId, to: newId, changed: &changed)
            }
        }
        guard changed else { return NavigationStep(state: state, effects: []) }
        var next = state
        next.paths = nextPaths
        return NavigationStep(state: next, effects: [])
    }

    static func pruneControllers(_ state: NavigationState, validSlotIds: Set<String>) -> NavigationStep {
        var next = state
        var changed = false
        for (dest, pages) in state.paths {
            let filtered = pages.filter { page in
                switch page {
                case let .controller(slotId), let .editBinding(slotId, _), let .deadZones(slotId),
                     let .inspector(slotId), let .checkButtons(slotId):
                    return validSlotIds.contains(slotId)
                default:
                    return true
                }
            }
            if filtered.count != pages.count {
                changed = true
                if filtered.isEmpty {
                    next.paths.removeValue(forKey: dest)
                } else {
                    next.paths[dest] = filtered
                }
            }
        }
        if let dirty = next.dirtySlotId, !validSlotIds.contains(dirty) {
            next.dirtySlotId = nil
            next.leaveGuarded = false
            next.pendingLeaveGuard = nil
            changed = true
        }
        return NavigationStep(state: changed ? next : state, effects: [])
    }

    static func pruneConnections(_ state: NavigationState, validConnectionIds: Set<String>) -> NavigationStep {
        var next = state
        var changed = false
        for (dest, pages) in state.paths {
            let filtered = pages.filter { page in
                switch page {
                case let .pcDetail(cid, _), let .appLibrary(cid):
                    return validConnectionIds.contains(cid)
                default:
                    return true
                }
            }
            if filtered.count != pages.count {
                changed = true
                if filtered.isEmpty {
                    next.paths.removeValue(forKey: dest)
                } else {
                    next.paths[dest] = filtered
                }
            }
        }
        return NavigationStep(state: changed ? next : state, effects: [])
    }

    static func guarded(_ state: NavigationState, _ move: NavigationMove) -> NavigationStep {
        guard state.leaveGuarded else { return applied(state, move, discardingCurrentTab: false) }
        var held = state
        held.pendingLeaveGuard = move
        return NavigationStep(state: held, effects: activation(for: move))
    }

    static func pushed(_ state: NavigationState, _ page: Page) -> NavigationStep {
        var next = state
        if let existingIndex = existingDeduplicatedIndex(in: next.path, for: page) {
            // NAV-MAC-4: pop back to existing page instead of stacking infinite EditBinding <-> Controller loops.
            next.path = Array(next.path.prefix(existingIndex + 1))
            next.pendingLeaveGuard = nil
            next.leaveGuarded = false
            restoreDirtyGuardIfNeeded(&next)
            return NavigationStep(state: next, effects: [])
        }
        let preservingDirtySlot = preservedDirtySlotOnPush(state: state, pushing: page)
        next.path.append(page)
        next.dirtySlotId = preservingDirtySlot
        next.leaveGuarded = false
        next.pendingLeaveGuard = nil
        return NavigationStep(state: next, effects: [])
    }

    static func toggledRail(_ state: NavigationState) -> NavigationStep {
        guard !state.railAutoCollapsed else { return NavigationStep(state: state, effects: []) }
        var next = state
        next.railPinnedCollapsed.toggle()
        return NavigationStep(state: next, effects: [.persistRail(collapsed: next.railPinnedCollapsed)])
    }

    static func windowMetricsUpdated(_ state: NavigationState, windowWidth: CGFloat, cardWidth: CGFloat) -> NavigationStep {
        let shouldAutoCollapse = railAutoCollapseNeeded(windowWidth: windowWidth, cardWidth: cardWidth)
        guard shouldAutoCollapse != state.railAutoCollapsed else { return NavigationStep(state: state, effects: []) }
        var next = state
        next.railAutoCollapsed = shouldAutoCollapse
        return NavigationStep(state: next, effects: [])
    }

    static func guardChanged(_ state: NavigationState, armed: Bool) -> NavigationStep {
        var next = state
        next.leaveGuarded = armed
        if armed, case let .editBinding(slotId, _) = state.path.last {
            next.dirtySlotId = slotId
        } else if !armed {
            next.pendingLeaveGuard = nil
            if case let .editBinding(slotId, _) = state.path.last, next.dirtySlotId == slotId {
                next.dirtySlotId = nil
            }
        }
        return NavigationStep(state: next, effects: [])
    }

    static func answered(_ state: NavigationState, _ answer: LeaveAnswer) -> NavigationStep {
        guard let move = state.pendingLeaveGuard else { return NavigationStep(state: state, effects: []) }
        switch answer {
        case .stay:
            var next = state
            next.pendingLeaveGuard = nil
            return NavigationStep(state: next, effects: [])
        case .leave:
            return applied(state, move, discardingCurrentTab: true)
        }
    }

    static func welcomeLeft(_ state: NavigationState, _ exit: WelcomeExit) -> NavigationStep {
        guard state.showingWelcome else { return NavigationStep(state: state, effects: []) }
        var next = state
        next.showingWelcome = false
        switch exit {
        case .skip:
            return NavigationStep(state: next, effects: [.markWelcomeComplete])
        case .finish:
            let walk = applied(next, .openSetup(seedSlotId: nil), discardingCurrentTab: false)
            return NavigationStep(state: walk.state, effects: [.markWelcomeComplete] + walk.effects)
        }
    }

    static func setupLeft(_ state: NavigationState, _ ending: SetupEnding) -> NavigationStep {
        var next = state
        next.leaveGuarded = false
        next.pendingLeaveGuard = nil
        let returnDest = next.setupReturnDestination ?? .home
        next.setupReturnDestination = nil
        next.paths.removeValue(forKey: .home)
        switch ending {
        case .applied:
            next.destination = .home
            return NavigationStep(state: next, effects: [.markWelcomeComplete])
        case .exited:
            next.destination = returnDest
            return NavigationStep(state: next, effects: [])
        }
    }
}

private extension NavigationReducerHelpers {

    static func mapReboundSlot(_ page: Page, from oldId: String, to newId: String, changed: inout Bool) -> Page {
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

    static func mapReboundConnection(_ page: Page, from oldId: String, to newId: String, changed: inout Bool) -> Page {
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

    static func applied(_ state: NavigationState, _ move: NavigationMove, discardingCurrentTab: Bool) -> NavigationStep {
        var next = state
        next.leaveGuarded = false
        next.pendingLeaveGuard = nil
        if discardingCurrentTab {
            next.dirtySlotId = nil
        }
        switch move {
        case let .select(destination):
            applySelect(&next, target: destination, current: state.destination, discardingCurrentTab: discardingCurrentTab)
        case .pop:
            next.path = Array(next.path.dropLast())
            restoreDirtyGuardIfNeeded(&next)
        case let .popToDepth(depth):
            next.path = Array(next.path.prefix(max(0, depth)))
            restoreDirtyGuardIfNeeded(&next)
        case .popToRoot:
            next.path = []
            next.dirtySlotId = nil
        case let .external(.showDestination(destination)):
            next.destination = destination
            next.path = []
            next.dirtySlotId = nil
        case let .external(.showPage(page)):
            applyShowPage(&next, page: page)
        case let .openSetup(seed):
            next.setupReturnDestination = state.destination
            next.destination = .home
            next.path = [.setup(seedSlotId: seed)]
        case let .openAppLibrary(cid):
            next.destination = .connections
            next.path = [.pcDetail(connectionId: cid, scrollToScreen: false), .appLibrary(connectionId: cid)]
        }
        return NavigationStep(state: next, effects: activation(for: move))
    }

    static func applySelect(
        _ next: inout NavigationState,
        target: Destination,
        current: Destination,
        discardingCurrentTab: Bool
    ) {
        if target == current {
            next.path = []
            next.dirtySlotId = nil
            return
        }
        if discardingCurrentTab {
            next.paths.removeValue(forKey: current)
        }
        next.destination = target
        restoreDirtyGuardIfNeeded(&next)
    }

    static func applyShowPage(_ next: inout NavigationState, page: Page) {
        if case let .appLibrary(cid) = page {
            next.destination = .connections
            next.path = [.pcDetail(connectionId: cid, scrollToScreen: false), .appLibrary(connectionId: cid)]
            return
        }
        next.destination = homeDestination(of: page)
        next.path = [page]
    }

    static func restoreDirtyGuardIfNeeded(_ state: inout NavigationState) {
        guard let dirty = state.dirtySlotId else { return }
        if case let .editBinding(slotId, _) = state.path.last, slotId == dirty {
            state.leaveGuarded = true
        } else if !state.path.contains(where: { isEditBinding($0, slotId: dirty) }) {
            state.dirtySlotId = nil
        }
    }

    static func isEditBinding(_ page: Page, slotId: String) -> Bool {
        if case let .editBinding(existing, _) = page {
            return existing == slotId
        }
        return false
    }

    static func activation(for move: NavigationMove) -> [NavigationEffect] {
        switch move {
        case .external: [.activateWindow]
        case .select, .pop, .popToDepth, .popToRoot, .openSetup, .openAppLibrary: []
        }
    }

    static func existingDeduplicatedIndex(in path: [Page], for page: Page) -> Int? {
        if path.last == page {
            return path.count - 1
        }
        switch page {
        case let .controller(slotId):
            return path.firstIndex { candidate in
                if case .controller(slotId) = candidate {
                    return true
                }
                return false
            }
        case let .editBinding(slotId, _):
            return path.firstIndex { isEditBinding($0, slotId: slotId) }
        default:
            return nil
        }
    }

    static func preservedDirtySlotOnPush(state: NavigationState, pushing page: Page) -> String? {
        if case let .controller(slotId) = page,
           state.leaveGuarded,
           case let .editBinding(editSlotId, _) = state.path.last,
           editSlotId == slotId
        {
            return slotId
        }
        return state.dirtySlotId
    }
}
