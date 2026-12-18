// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishEngine
import SwiftUI

/// Unified single-page Controller & Binding view (D-82):
/// Header + inline Input path (`Standard` | `Direct`), full-width bordered
/// `Destination` + `Emulate as` beside live 12-feature `What carries` matrix,
/// separated `THIS CONTROLLER` immediate M-2 switches & tuning, and pinned
/// `BindingBar` (`Unbind` / `Discard` / filled `Bind` or `Apply`) with
/// twin-slot alias tracking across `Standard <-> Direct` swaps.
struct ControllerPage: View {

    @Environment(AppModel.self) var model
    @Environment(NavigationStore.self) var navigation
    @Environment(DishNotificationCenter.self) var notifications

    let slotId: String

    @State private var pendingUnbind: UnbindConfirmation?
    private let words = L10n.app

    private var state: ControllerPageState {
        controllerPageState(
            ControllerDetailInputs(
                slotId: slotId,
                slots: model.slots,
                connections: model.connections,
                facts: model.bindingPageFacts,
                moonlight: model.connectionsFacts.moonlight,
                micPermitted: model.micPermitted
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
                    ApplyOverlay(state: overlay, cancel: model.cancelApply) {
                        closeOverlay(detail)
                    }
                }
            }
            .onChange(of: dirtyFlag(for: state)) { _, dirty in navigation.send(.guardLeave(dirty)) }
            .onChange(of: model.bindingPageFacts.slotAliases) { _, aliases in syncTwinSlotId(aliases) }
            .sensoryFeedback(trigger: applyFeedback(for: state)) { _, outcome in
                sensoryFeedbackForApply(outcome)
            }
            .onAppear {
                model.pageAppeared(.controller(slotId: slotId))
                syncTwinSlotId(model.bindingPageFacts.slotAliases)
            }
            .onDisappear { model.pageDisappeared(.controller(slotId: slotId)) }
    }

    @ViewBuilder
    private func content(for state: ControllerPageState) -> some View {
        switch state {
        case let .missing(title, message):
            EmptyStateCard(title: title, message: message)
                .dishReadingColumn()
                .frame(maxHeight: .infinity, alignment: .top)
        case let .loaded(detail):
            loadedBody(detail)
        }
    }

    private func loadedBody(_ detail: ControllerDetailLoadedState) -> some View {
        VStack(spacing: 0) {
            if let banner = detail.errorBanner {
                ErrorBanner(message: banner, onDismiss: model.dismissApply)
                    .frame(maxWidth: DishSize.contentMaxGrid, alignment: .leading)
                    .padding(.horizontal, DishSpace.page)
                    .padding(.top, DishSpace.s4)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: DishSpace.sectionGap) {
                    headerCard(detail)
                    if let path = detail.path {
                        pathCard(path, slotId: detail.id, deviceKey: detail.helpSupportDeviceKey)
                    }
                    bindingColumns(detail)
                    thisController(detail)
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
                Button(unbind.confirm, role: .destructive) { confirmUnbind(unbind) }
                Button(unbind.cancel, role: .cancel) { pendingUnbind = nil }
            }
        } message: {
            if let unbind = pendingUnbind {
                Text(unbind.message)
            }
        }
    }

    private func headerCard(_ detail: ControllerDetailLoadedState) -> some View {
        HStack(spacing: DishSpace.s5) {
            Image(systemName: "gamecontroller.fill")
                .dishFont(.tileGlyph)
                .foregroundColor(DishTheme.brandGlyph)
            VStack(alignment: .leading, spacing: DishSpace.s1) {
                Text(detail.name)
                    .dishFont(.title3)
                    .foregroundColor(DishTheme.onSurface)
                Text(detail.detailLine)
                    .dishFont(.caption)
                    .foregroundColor(DishTheme.muted)
            }
            Spacer(minLength: 0)
            if let battery = detail.batteryText {
                Text(battery)
                    .dishFont(.monoDetail, tabular: true)
                    .foregroundColor(DishTheme.muted)
            }
        }
        .padding(DishSpace.s6)
        .background(RoundedRectangle(cornerRadius: DishSize.cardRadius, style: .continuous).fill(DishTheme.surface))
        .overlay(
            RoundedRectangle(cornerRadius: DishSize.cardRadius, style: .continuous)
                .strokeBorder(DishTheme.cardStroke, lineWidth: DishSize.hairline)
        )
    }

    private func pathCard(_ path: PadPathState, slotId: String, deviceKey: String?) -> some View {
        PadPathSection(
            state: path,
            actions: PadPathSection.Actions(
                check: { model.startInputCheck(slotId: slotId) },
                pick: { _ = model.pickInputPath(slotId: slotId, $0) },
                helpSupport: {
                    if let deviceKey {
                        navigation.send(.push(.helpSupport(deviceKey: deviceKey)))
                    }
                }
            )
        )
        .padding(DishSpace.s6)
        .background(RoundedRectangle(cornerRadius: DishSize.cardRadius, style: .continuous).fill(DishTheme.surface))
        .overlay(
            RoundedRectangle(cornerRadius: DishSize.cardRadius, style: .continuous)
                .strokeBorder(DishTheme.cardStroke, lineWidth: DishSize.hairline)
        )
    }

    private func bindingColumns(_ detail: ControllerDetailLoadedState) -> some View {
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
                    pick: { model.editBinding(.chooseDestination($0)) },
                    manage: { navigation.send(.select(.connections)) },
                    custom: { model.openCustomConnection() },
                    pickApp: { hostId, appId in model.pickMoonlightApp(hostId, appId: appId) }
                )
                if let emulate = detail.emulate {
                    EmulateSelectionSection(state: emulate) {
                        model.editBinding(.chooseType($0))
                    }
                }
            }
            ControllerMatrixCard(
                title: detail.matrixTitle,
                summary: detail.matrixSummary,
                rows: detail.matrix
            )
        }
    }

    private func thisController(_ detail: ControllerDetailLoadedState) -> some View {
        ThisControllerSection(
            sectionTitle: detail.thisControllerTitle,
            detail: detail,
            setSwitch: { feature, on in model.setSlotSwitch(feature, on: on, slotId: detail.id) },
            setTouchpad: { pick in model.setTouchpadPick(pick, slotId: detail.id) },
            goToSettings: { navigation.send(.select(.settings)) },
            openDeadZones: { navigation.send(.push(.deadZones(slotId: detail.id))) },
            openInspector: { navigation.send(.push(.inspector(slotId: detail.id))) },
            openCheckButtons: { navigation.send(.push(.checkButtons(slotId: detail.id))) },
            openHelpSupport: { key in navigation.send(.push(.helpSupport(deviceKey: key))) }
        )
    }

    private func barActions(_ detail: ControllerDetailLoadedState) -> BindingBar.Actions {
        BindingBar.Actions(
            unbind: { requestUnbind(detail) },
            cancel: { model.editBinding(.reset) },
            apply: { model.applyBinding(detail.draft) }
        )
    }

    private func dirtyFlag(for state: ControllerPageState) -> Bool {
        guard case let .loaded(detail) = state else { return false }
        return detail.dirty
    }

    private func applyFeedback(for state: ControllerPageState) -> ApplyFeedbackOutcome {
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

    private func closeOverlay(_ detail: ControllerDetailLoadedState) {
        let landed = detail.popsOnClose
        model.dismissApply()
        if landed {
            navigation.send(.pop)
        }
    }

    private func confirmUnbind(_ unbind: UnbindConfirmation) {
        pendingUnbind = nil
        model.unbindFromDraft()
    }

    private func requestUnbind(_ detail: ControllerDetailLoadedState) {
        if detail.binding.isStreaming {
            pendingUnbind = unbindConfirmation(
                slotId: detail.id,
                controllerName: detail.name,
                pcName: detail.binding.destinationName,
                words: words
            )
            return
        }
        let previousConnection = detail.draft.original.connectionId
        model.unbindFromDraft()
        if let previousConnection {
            let undo = DishNotification.Action(label: words.undo) {
                model.undoUnbindAndBind(slotId: detail.id, connectionId: previousConnection)
            }
            notifications.info(title: words.unboundToast(detail.name), action: undo, key: "unbind.\(detail.id)")
        }
    }

    private func sceneTarget(for detail: ControllerDetailLoadedState) -> FocusedCardTarget {
        let groups = controllerCardCommandGroups(detail.commandSpec, words: words)
        return FocusedCardTarget(
            id: detail.id,
            kind: .controller,
            groups: groups,
            canOpen: false,
            copyableText: detail.name
        ) { command in
            switch command {
            case .allow: model.setSlotSwitch(.mic, on: true, slotId: detail.id)
            case .useDirect: _ = model.pickInputPath(slotId: detail.id, .direct)
            case .checkButtons: navigation.send(.push(.checkButtons(slotId: detail.id)))
            case .unbind: requestUnbind(detail)
            default: break
            }
        }
    }
}
