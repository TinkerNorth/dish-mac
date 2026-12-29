// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishEngine
import SwiftUI

/// Dedicated Binding draft editor (D-88): strictly Draft + `Bind` / `Apply` / `Unbind`
/// with `N-14` dirty-draft leave guard, 2-column desktop layout (`>= 720 pt`),
/// `Controller settings ›` link, and live `What reaches your game` with inline quick-fixes.
struct EditBindingPage: View {

    @Environment(ControllersStore.self) var controllers
    @Environment(ConnectionsStore.self) var connections
    @Environment(SettingsStore.self) var settingsStore
    @Environment(NavigationStore.self) var navigation
    @Environment(DishNotificationCenter.self) var notifications

    let slotId: String
    let preselectedConnectionId: String?

    @State private var pendingUnbind: UnbindConfirmation?
    @State private var consumedPreselection = false
    private let words = L10n.app

    private var state: EditBindingPageState {
        editBindingPageState(
            EditBindingInputs(
                slotId: slotId,
                preselectedConnectionId: activePreselectedConnectionId(preselectedConnectionId, consumed: consumedPreselection),
                slots: controllers.slots,
                offlineSlots: controllers.offlineSlots,
                connections: connections.connections,
                facts: controllers.bindingPageFacts,
                moonlight: connections.facts.moonlight,
                micPermitted: controllers.micPermitted
            ),
            words: words
        )
    }

    private var unbindPresented: Binding<Bool> {
        Binding(get: { pendingUnbind != nil }, set: {
            if !$0 {
                pendingUnbind = nil
            }
        })
    }

    private var leaveAsked: Binding<Bool> {
        Binding(get: { navigation.state.pendingLeaveGuard != nil }, set: { dismissedLeaveDialog($0) })
    }

    var body: some View {
        let state = state
        content(for: state)
            .overlay {
                if case let .loaded(detail) = state, let overlay = detail.overlay {
                    ApplyOverlay(state: overlay, cancel: controllers.cancelApply) {
                        closeOverlay(detail)
                    }
                }
            }
            .onChange(of: dirtyFlag(for: state), initial: true) { _, dirty in navigation.send(.guardLeave(dirty)) }
            .onChange(of: controllers.bindingPageFacts.slotAliases) { _, aliases in syncTwinSlotId(aliases) }
            .sensoryFeedback(trigger: applyFeedback(for: state)) { _, outcome in
                sensoryFeedbackForApply(outcome)
            }
            .onAppear {
                handleAppear(state: state)
            }
            .onDisappear {
                handleDisappear()
            }
    }

    private func handleAppear(state: EditBindingPageState) {
        let seed = activePreselectedConnectionId(preselectedConnectionId, consumed: consumedPreselection)
        consumedPreselection = true
        settingsStore.pageAppeared(.editBinding(slotId: slotId, preselectedConnectionId: seed))
        syncTwinSlotId(controllers.bindingPageFacts.slotAliases)
        navigation.send(.guardLeave(dirtyFlag(for: state)))
    }

    private func handleDisappear() {
        let aliases = controllers.bindingPageFacts.slotAliases
        let stillOnStack = isEditBindingStillOnStack(path: navigation.state.path, slotId: slotId, aliases: aliases)
        if stillOnStack {
            controllers.pauseEditBindingDiscovery()
        } else {
            settingsStore.pageDisappeared(.editBinding(slotId: slotId, preselectedConnectionId: nil))
        }
    }

    @ViewBuilder
    private func content(for state: EditBindingPageState) -> some View {
        switch state {
        case let .missing(title, message):
            EmptyStateCard(title: title, message: message)
                .dishReadingColumn()
                .frame(maxHeight: .infinity, alignment: .top)
        case let .loaded(detail):
            loadedBody(detail)
        }
    }

    private func loadedBody(_ detail: EditBindingLoadedState) -> some View {
        VStack(spacing: 0) {
            if let banner = detail.errorBanner {
                ErrorBanner(message: banner, onDismiss: controllers.dismissApply)
                    .frame(maxWidth: DishSize.contentMaxGrid, alignment: .leading)
                    .padding(.horizontal, DishSpace.page)
                    .padding(.top, DishSpace.s4)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: DishSpace.sectionGap) {
                    EditBindingIdentityHeader(detail: detail) {
                        navigation.send(.push(.controller(slotId: detail.id)))
                    }
                    BindingFeaturesDetail(features: detail.features)
                    bindingColumns(detail)
                }
                .dishGridColumn()
                .padding(.bottom, DishSpace.page)
            }
            Divider()
            BindingBar(state: detail.bar, actions: barActions(detail))
        }
        .focusedSceneValue(\.focusedCardTarget, sceneTarget(for: detail))
        .confirmationDialog(detail.leave.title, isPresented: leaveAsked, titleVisibility: .visible) {
            Button(detail.leave.discard, role: .destructive) { navigation.send(.leaveGuard(.leave)) }
            Button(detail.leave.keep, role: .cancel) { navigation.send(.leaveGuard(.stay)) }
        } message: {
            Text(detail.leave.message)
        }
        .confirmationDialog(unbindDialogTitle(pendingUnbind), isPresented: unbindPresented, titleVisibility: .visible) {
            if let unbind = pendingUnbind {
                Button(unbind.confirm, role: .destructive) { confirmUnbind() }
                Button(unbind.cancel, role: .cancel) { pendingUnbind = nil }
            }
        } message: {
            if let unbind = pendingUnbind {
                Text(unbind.message)
            }
        }
    }

    private func bindingColumns(_ detail: EditBindingLoadedState) -> some View {
        TwoColumnLayout(
            breakpoint: DishSize.bindingTwoColumnBreakpoint,
            leading: 1,
            spacing: DishSpace.sectionGap,
            singleColumnMaxWidth: DishSize.contentMaxReading,
            maxGridWidth: DishSize.contentMaxGrid,
            horizontalPadding: 0
        ) {
            VStack(alignment: .leading, spacing: DishSpace.sectionGap) {
                DestinationSection(
                    state: detail.destination,
                    pick: { controllers.editBinding(.chooseDestination($0)) },
                    manage: { navigation.send(.select(.connections)) },
                    custom: { connections.openCustomConnection() },
                    pickApp: { hostId, appId in connections.perform(.pickMoonlightApp(hostId: hostId, appId: appId)) }
                )
                if let emulate = detail.emulate {
                    EmulateSelectionSection(state: emulate) {
                        controllers.editBinding(.chooseType($0))
                    }
                }
            }
            ControllerMatrixCard(
                title: detail.matrixTitle,
                summary: detail.matrixSummary,
                rows: detail.matrix,
                onQuickFix: { applyQuickFix($0, slotId: detail.id) }
            )
        }
    }

    private func barActions(_ detail: EditBindingLoadedState) -> BindingBar.Actions {
        BindingBar.Actions(
            unbind: { requestUnbind(detail) },
            cancel: { controllers.editBinding(.reset) },
            apply: { controllers.applyBinding(detail.draft) }
        )
    }

    private func applyQuickFix(_ fix: FeatureQuickFix, slotId: String) {
        switch fix {
        case .switchToDirect:
            _ = controllers.pickInputPath(slotId: slotId, .direct)
        case .allowMicrophone:
            controllers.setSlotSwitch(.mic, on: true, slotId: slotId)
        }
    }

    private func dirtyFlag(for state: EditBindingPageState) -> Bool {
        guard case let .loaded(detail) = state else { return false }
        return detail.dirty
    }

    private func applyFeedback(for state: EditBindingPageState) -> ApplyFeedbackOutcome {
        guard case let .loaded(detail) = state else { return .none }
        return detail.applyFeedback
    }

    private func syncTwinSlotId(_ aliases: [String: String]) {
        let resolved = resolveAliasChain(slotId, aliases: aliases)
        if resolved != slotId {
            navigation.send(.rebindSlotId(from: slotId, to: resolved))
        }
    }

    private func dismissedLeaveDialog(_ shown: Bool) {
        if !shown, navigation.state.pendingLeaveGuard != nil {
            navigation.send(.leaveGuard(.stay))
        }
    }

    private func closeOverlay(_ detail: EditBindingLoadedState) {
        let landed = detail.popsOnClose
        controllers.dismissApply()
        if landed {
            navigation.send(.pop)
        }
    }

    private func confirmUnbind() {
        pendingUnbind = nil
        controllers.unbindFromDraft()
    }

    private func requestUnbind(_ detail: EditBindingLoadedState) {
        if detail.isStreaming {
            pendingUnbind = unbindConfirmation(
                slotId: detail.id,
                controllerName: detail.name,
                pcName: detail.destinationName,
                words: words
            )
            return
        }
        let previousConnection = detail.draft.original.connectionId
        controllers.unbindFromDraft()
        if let previousConnection, detail.isConnected {
            let undo = DishNotification.Action(label: words.undo) {
                controllers.undoUnbindAndBind(slotId: detail.id, connectionId: previousConnection)
            }
            notifications.info(title: words.unboundToast(detail.name), action: undo, key: "unbind.\(detail.id)")
        }
    }

    private func sceneTarget(for detail: EditBindingLoadedState) -> FocusedCardTarget {
        let isBound = detail.draft.original.connectionId != nil
        let groups = editBindingDetailCommandGroups(detail.commandSpec, isBound: isBound, words: words)
        return FocusedCardTarget(
            id: detail.id,
            kind: .binding,
            groups: groups,
            canOpen: false,
            copyableText: detail.name
        ) { command in
            switch command {
            case .pair:
                if let cid = editBindingTargetConnectionId(detail) {
                    connections.perform(.pair(cid))
                }
            case .reconnect:
                if let cid = editBindingTargetConnectionId(detail) {
                    connections.perform(.reconnect(cid))
                }
            case .allow: controllers.setSlotSwitch(.mic, on: true, slotId: detail.id)
            case .switchToDirect: _ = controllers.pickInputPath(slotId: detail.id, .direct)
            case .unbind: requestUnbind(detail)
            default: break
            }
        }
    }
}
