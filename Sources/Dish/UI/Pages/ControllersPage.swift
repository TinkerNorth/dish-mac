// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishEngine
import SwiftUI

/// Place 2: Hardware & Capabilities focused Controllers page (`C0`–`C15`, D-88).
/// Fixed 340 × 178 / 202 pt cards with roving single-Tab-stop focus (D-51),
/// exact Mac context menus (D-49), VoiceOver `Controllers` rotor (D-52),
/// menu-bar `@FocusedValue` targeting (D-50), and Direct offers below.
struct ControllersPage: View {

    @Environment(AppModel.self) var model

    private let words = L10n.app

    private var state: ControllersPageState {
        controllersPageState(
            slots: model.slots,
            offlineSlots: model.offlineSlots,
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

    @Environment(AppModel.self) private var model
    @Environment(NavigationStore.self) private var navigation

    var body: some View {
        VStack(spacing: 0) {
            if let status = state.registrationStatus {
                HStack(spacing: DishSpace.s4) {
                    DishSpinner(size: DishSize.buttonSpinner)
                        .accessibilityHidden(true)
                    Text(status)
                        .dishFont(.detail)
                        .foregroundColor(DishTheme.muted)
                }
                .padding(.horizontal, DishSpace.page)
                .padding(.top, DishSpace.s5)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: DishSpace.s5) {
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
    }

    @ViewBuilder
    private var content: some View {
        switch state.content {
        case .empty:
            HomeEmptyControllerCard(
                title: state.emptyTile.title,
                hint: state.emptyTile.hint,
                actionLabel: state.emptyTile.action
            ) {
                navigation.send(.openSetup(seedSlotId: nil))
            }
        case .cards:
            if !state.tiles.isEmpty {
                ControllerInventoryGrid(tiles: state.tiles, rotorTitle: state.rotorTitle)
            }
        }
    }

    private func pickPath(_ source: InputSource, _ slotId: String) {
        _ = model.pickInputPath(slotId: slotId, source)
    }
}

/// Shared hardware cards and keyboard commands on Home and Controllers.
struct ControllerInventoryGrid: View {
    let tiles: [HomeControllerCardModel]
    let rotorTitle: String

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
        RovingCardGrid(
            items: tiles,
            rotorTitle: rotorTitle,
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
                    onFix: { runControllerFix(card, model: model) },
                    onAction: { runControllerAction(card, navigation: navigation) }
                )
                .cardCommands(groups) {
                    runControllerCommand($0, card: card, model: model, navigation: navigation) {
                        requestUnbind(card)
                    }
                }
            }
        )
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

    private var focusedTarget: FocusedCardTarget? {
        guard let id = focusedControllerId,
              let card = tiles.first(where: { $0.id == id }) else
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

    private func requestUnbind(_ card: HomeControllerCardModel) {
        pendingUnbind = performControllerUnbind(card, model: model, notifications: notifications, words: words)
    }

    private func confirmUnbind(_ slotId: String) {
        pendingUnbind = nil
        model.unbind(slotId: slotId)
    }
}
