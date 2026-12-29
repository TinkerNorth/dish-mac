// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishEngine
import SwiftUI

/// Set up Dish, the desktops' wizard as a page pushed onto Home: the stage
/// pips pinned above, one question at a time, the footer pinned below with
/// Back, Cancel, where the walk stands and its one way on. Nothing is sent
/// until Review's Bind, shown by the in-page "Applying binding…" overlay.
/// Past the first page, leaving asks first; a lost host or an unplugged pad
/// stops the walk in the page.
struct SetupPage: View {

    @Environment(ControllersStore.self) var controllers
    @Environment(ConnectionsStore.self) var connections
    @Environment(SettingsStore.self) var settingsStore
    @Environment(NavigationStore.self) var navigation
    let seedSlotId: String?

    private var state: SetupPageState {
        setupPageState(SetupInputs(
            slots: controllers.slots,
            connections: connections.connections,
            facts: connections.setupPageFacts,
            openPairing: connections.pairing.openPairing,
            moonlightPin: connections.pairing.moonlightPin
        ))
    }

    var body: some View {
        let state = state
        content(state.walk)
            .confirmationDialog(state.leave.title, isPresented: leaveAsked, titleVisibility: .visible) {
                Button(state.leave.discard, role: .destructive, action: leave)
                Button(state.leave.keep, role: .cancel, action: stay)
            } message: {
                Text(state.leave.message)
            }
            .onChange(of: state.guarded) { _, guarded in armGuard(guarded) }
            .sensoryFeedback(trigger: state.applyFeedback) { _, outcome in
                sensoryFeedbackForApply(outcome)
            }
            .onAppear { settingsStore.pageAppeared(.setup(seedSlotId: seedSlotId)) }
            .onDisappear { settingsStore.pageDisappeared(.setup(seedSlotId: seedSlotId)) }
    }

    @ViewBuilder
    private func content(_ walk: SetupWalkState?) -> some View {
        if let walk {
            VStack(alignment: .leading, spacing: 0) {
                VStack(alignment: .leading, spacing: DishSpace.s4) {
                    StepPips(pips: walk.stages)
                    StepPips(pips: walk.subSteps)
                    if let searchStatus = walk.searchStatus {
                        DiscoveryProgress(label: searchStatus)
                    }
                }
                .frame(maxWidth: DishSize.setupColumn, alignment: .leading)
                .padding(.horizontal, DishSpace.page)
                .padding(.vertical, DishSpace.s6)
                .frame(maxWidth: .infinity, alignment: .center)
                Divider()
                ScrollView {
                    stepArea(walk)
                        .dishSetupColumn()
                }
                Divider()
                SetupFooter(state: walk.footer, actions: footerActions)
            }
            .overlay {
                if let overlay = walk.overlay {
                    ApplyOverlay(state: overlay, cancel: controllers.cancelApply, close: closeOverlay)
                }
            }
        } else {
            Color.clear
        }
    }

    /// A blocker stands in for the step until it is answered.
    @ViewBuilder
    private func stepArea(_ walk: SetupWalkState) -> some View {
        if let blocker = walk.blocker {
            BlockerCard(state: blocker, startOver: connections.startSetupOver, exit: exit)
        } else {
            SetupStepView(content: walk.content) {
                navigation.send(.select(.connections))
            }
        }
    }

    private var footerActions: SetupFooter.Actions {
        SetupFooter.Actions(back: connections.setupBack, cancel: cancel, primary: connections.setupNext)
    }

    /// The guard's question is up while a move it holds waits for an answer.
    private var leaveAsked: Binding<Bool> {
        Binding(get: { navigation.state.pendingLeaveGuard != nil }, set: { dismissedQuestion($0) })
    }

    private func dismissedQuestion(_ shown: Bool) {
        if !shown, navigation.state.pendingLeaveGuard != nil {
            stay()
        }
    }

    private func armGuard(_ guarded: Bool) {
        navigation.send(.guardLeave(guarded))
    }

    private func leave() {
        navigation.send(.leaveGuard(.leave))
    }

    private func stay() {
        navigation.send(.leaveGuard(.stay))
    }

    /// Cancel and Esc leave the way the rail does, through the guard.
    private func cancel() {
        navigation.send(.pop)
    }

    /// A blocker's Exit: the walk ends without asking, nothing was sent.
    private func exit() {
        navigation.send(.setupEnded(.exited))
    }

    /// Done ends the walk on Home; a failure stays, the answers intact.
    private func closeOverlay() {
        let landed = state.landed
        controllers.dismissApply()
        if landed {
            navigation.send(.setupEnded(.applied))
        }
    }
}

/// The footer pinned under the walk: Back, Cancel, the position and its
/// advice, and the one primary.
struct SetupFooter: View {

    struct Actions {
        let back: () -> Void
        let cancel: () -> Void
        let primary: () -> Void
    }

    let state: SetupFooterState
    let actions: Actions

    var body: some View {
        HStack(spacing: DishSpace.s4) {
            Button(state.back, action: actions.back)
                .buttonStyle(.bordered)
                .buttonBorderShape(.roundedRectangle(radius: DishSize.controlRadius))
                .disabled(!state.backEnabled)
            Button(state.cancel, action: actions.cancel)
                .buttonStyle(.bordered)
                .buttonBorderShape(.roundedRectangle(radius: DishSize.controlRadius))
                .keyboardShortcut(.cancelAction)
            Text(state.hint)
                .dishFont(.caption)
                .foregroundColor(DishTheme.muted)
                .lineLimit(1)
            Spacer()
            Button(action: actions.primary) {
                Text(state.primary)
                    .foregroundColor(DishTheme.onPrimary)
            }
            .buttonStyle(.borderedProminent)
            .tint(DishTheme.primary)
            .buttonBorderShape(.roundedRectangle(radius: DishSize.controlRadius))
            .disabled(!state.primaryEnabled)
            .keyboardShortcut(.defaultAction)
        }
        .frame(maxWidth: DishSize.setupColumn, alignment: .leading)
        .padding(.horizontal, DishSpace.page)
        .padding(.vertical, DishSpace.s6)
        .frame(maxWidth: .infinity, alignment: .center)
    }
}
