// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishEngine
import SwiftUI

/// Place 1: Pure-Bindings Home (D-88).
/// Displays calm `N-1` readiness pill for unbound controllers and a `RovingCardGrid`
/// of fixed 340 × 198 / 226 pt `HomeBindingCard`s (or `B0` empty card).
struct HomePage: View {

    @Environment(AppModel.self) var model

    private let words = L10n.app

    private var state: HomePageState {
        homePageState(
            HomeInputs(
                slots: model.slots,
                offlineSlots: model.offlineSlots,
                connections: model.connections,
                surface: model.controllerGridFacts,
                micPermitted: model.micPermitted,
                failedApplySlotIds: failedApplySlotIds(from: model.bindingFacts)
            ),
            words: words
        )
    }

    var body: some View {
        HomePageContent(state: state)
            .onAppear { model.pageAppeared(.home) }
            .onDisappear { model.pageDisappeared(.home) }
    }
}

/// Isolates roving focus and confirmation dialog state from `HomePage` so arrow-key
/// navigation updates `@FocusedValue` without re-mapping the Bindings grid.
private struct HomePageContent: View {

    let state: HomePageState

    @Environment(AppModel.self) var model
    @Environment(NavigationStore.self) var navigation
    @Environment(DishNotificationCenter.self) var notifications

    @State private var focusedBindingId: String?
    @State private var pendingUnbind: UnbindConfirmation?

    private let words = L10n.app

    private var unbindPresented: Binding<Bool> {
        Binding(get: { pendingUnbind != nil }, set: {
            if !$0 {
                pendingUnbind = nil
            }
        })
    }

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: DishSpace.sectionGap) {
                    if let pill = state.readyControllersPill {
                        ReadinessPill(state: pill) {
                            navigation.send(.select(.controllers))
                        }
                    }
                    bindingsSection
                }
                .dishGridColumn()
                .padding(.bottom, DishSize.floatingClearance)
            }
            LiveTelemetryFooter()
        }
        .focusedValue(\.focusedCardTarget, focusedTarget)
        .confirmationDialog(
            unbindDialogTitle(pendingUnbind),
            isPresented: unbindPresented,
            titleVisibility: .visible
        ) {
            if let unbind = pendingUnbind {
                Button(unbind.confirm, role: .destructive) { confirmUnbind(unbind.slotId) }
                Button(unbind.cancel, role: .cancel) { pendingUnbind = nil }
            }
        } message: {
            if let unbind = pendingUnbind {
                Text(unbind.message)
            }
        }
    }

    private var bindingsSection: some View {
        VStack(alignment: .leading, spacing: DishSpace.s5) {
            HStack(spacing: DishSpace.s4) {
                SectionHeader(title: state.bindingsSectionTitle)
                Spacer()
                if let addTitle = state.addBindingTitle {
                    Button {
                        navigation.send(.openSetup(seedSlotId: nil))
                    } label: {
                        HStack(spacing: DishSpace.s2) {
                            Image(systemName: "plus")
                            Text(addTitle)
                        }
                    }
                    .buttonStyle(.bordered)
                    .buttonBorderShape(.roundedRectangle(radius: DishSize.controlRadius))
                }
            }
            if state.bindings.isEmpty {
                HomeEmptyBindingCard(
                    title: state.emptyBinding.title,
                    hint: state.emptyBinding.hint,
                    actionLabel: state.emptyBinding.action
                ) {
                    navigation.send(.openSetup(seedSlotId: nil))
                }
            } else {
                RovingCardGrid(
                    items: state.bindings,
                    rotorTitle: state.bindingsSectionTitle,
                    itemName: \.name,
                    rotorLabel: \.statusSummary,
                    onOpen: { openBinding($0.id) },
                    onFocusChange: { focusedBindingId = $0 },
                    card: { card, isCurrent in
                        let groups = bindingCardCommandGroups(card.commandSpec, words: words)
                        HomeBindingCard(
                            visual: card.visual,
                            buttonsFocusable: isCurrent,
                            onOpen: { openBinding(card.id) },
                            onFix: { runBindingFix(card, model: model, navigation: navigation) },
                            onPrimaryAction: { runBindingPrimaryAction(card, navigation: navigation) },
                            onEditBinding: { openBinding(card.id) },
                            ratesContent: {
                                BindingRatesLeaf(context: card.ratesContext)
                            }
                        )
                        .cardCommands(groups) {
                            runBindingCommand($0, card: card, model: model, navigation: navigation) {
                                requestUnbind(card)
                            }
                        }
                    }
                )
            }
        }
    }

    private var focusedTarget: FocusedCardTarget? {
        guard let id = focusedBindingId, let card = state.bindings.first(where: { $0.id == id }) else { return nil }
        let groups = bindingCardCommandGroups(card.commandSpec, words: words)
        return FocusedCardTarget(
            id: id,
            kind: .binding,
            groups: groups,
            canOpen: true,
            copyableText: card.copyableText
        ) { command in
            runBindingCommand(command, card: card, model: model, navigation: navigation) {
                requestUnbind(card)
            }
        }
    }

    private func openBinding(_ slotId: String) {
        navigation.send(.push(.editBinding(slotId: slotId, preselectedConnectionId: nil)))
    }

    private func requestUnbind(_ card: HomeBindingCardModel) {
        pendingUnbind = performBindingUnbind(card, model: model, notifications: notifications, words: words)
    }

    private func confirmUnbind(_ slotId: String) {
        pendingUnbind = nil
        model.unbind(slotId: slotId)
    }
}
