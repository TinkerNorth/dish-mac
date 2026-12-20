// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishEngine
import SwiftUI

/// Controllers: unified 340 pt deterministic controller card grid with roving
/// single-Tab-stop focus (D-51), Mac context menus (D-49), VoiceOver actions
/// and `Controllers` rotor (D-52), menu-bar `@FocusedValue` targeting (D-50),
/// D-71 Unbind confirmation/Undo toast, direct-mode offers, and live telemetry.
struct ControllersPage: View {

    @Environment(AppModel.self) var model

    private let words = L10n.app

    private var state: ControllersPageState {
        controllersPageState(
            slots: model.slots,
            surface: model.controllerGridFacts,
            connections: model.connections,
            micPermitted: model.micPermitted,
            words: words
        )
    }

    var body: some View {
        ControllersPageContent(state: state)
            .onAppear { model.pageAppeared(.controllers) }
            .onDisappear { model.pageDisappeared(.controllers) }
    }
}

/// Isolates roving focus and unbind dialog state from `ControllersPage` so arrow-key
/// navigation updates `@FocusedValue` without re-mapping the controller card grid.
private struct ControllersPageContent: View {

    let state: ControllersPageState

    @Environment(AppModel.self) var model
    @Environment(NavigationStore.self) var navigation
    @Environment(DishNotificationCenter.self) var notifications

    @State private var focusedControllerId: String?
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
                LazyVStack(alignment: .leading, spacing: DishSpace.s5) {
                    if state.registering {
                        DishSpinner(size: DishSize.buttonSpinner)
                    }
                    content
                    ForEach(state.offers) { offer in
                        DirectOfferCard(state: offer, pick: pickPath, retry: model.retryDirectClaim)
                    }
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

    @ViewBuilder
    private var content: some View {
        switch state.content {
        case let .empty(title, body):
            EmptyStateCard(title: title, message: body)
        case .cards:
            if !state.tiles.isEmpty {
                RovingCardGrid(
                    items: state.tiles,
                    rotorTitle: state.rotorTitle,
                    itemName: \.name,
                    rotorLabel: \.statusSummary,
                    onOpen: { openController($0.id) },
                    onFocusChange: { focusedControllerId = $0 },
                    card: { card, isCurrent in
                        let groups = controllerCardCommandGroups(card.commandSpec, words: words)
                        HomeControllerCard(
                            visual: card.visual,
                            buttonsFocusable: isCurrent,
                            onOpen: { openController(card.id) },
                            onFix: { runControllerFix(card, model: model, navigation: navigation) },
                            onKeyAction: { runControllerKeyAction(card, navigation: navigation) },
                            onConfigure: { openController(card.id) },
                            ratesContent: { colWidth in
                                HomeControllerRatesLeaf(slotId: card.id, hasMotion: card.hasMotion, columnWidth: colWidth)
                            }
                        )
                        .cardCommands(groups) {
                            runControllerCommand($0, card: card, model: model, navigation: navigation) {
                                requestUnbind(card)
                            }
                        }
                    }
                )
            }
        }
    }

    private var focusedTarget: FocusedCardTarget? {
        guard let id = focusedControllerId,
              let card = state.tiles.first(where: { $0.id == id }) else
        {
            return nil
        }
        let groups = controllerCardCommandGroups(card.commandSpec, words: words)
        return FocusedCardTarget(
            id: id,
            kind: .controller,
            groups: groups,
            canOpen: true,
            copyableText: card.copyableText
        ) { command in
            runControllerCommand(command, card: card, model: model, navigation: navigation) {
                requestUnbind(card)
            }
        }
    }

    private func openController(_ slotId: String) {
        navigation.send(.push(.controller(slotId: slotId)))
    }

    private func pickPath(_ source: InputSource, _ slotId: String) {
        model.pickInputPath(slotId: slotId, source)
    }

    private func requestUnbind(_ card: HomeControllerCardModel) {
        pendingUnbind = performControllerUnbind(card, model: model, notifications: notifications, words: words)
    }

    private func confirmUnbind(_ slotId: String) {
        pendingUnbind = nil
        model.unbind(slotId: slotId)
    }
}
