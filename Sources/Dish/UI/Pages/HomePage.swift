// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishEngine
import SwiftUI

/// Home: 2-column 340 pt deterministic Controller cards (C0–C32) and PC cards
/// (P0–P29) with roving single-Tab-stop focus (D-51), Mac context menus (D-49),
/// VoiceOver actions & rotors (D-52), and menu-bar `@FocusedValue` targeting (D-50).
struct HomePage: View {

    @Environment(AppModel.self) var model
    @Environment(NavigationStore.self) var navigation
    @Environment(DishNotificationCenter.self) var notifications

    @State private var focusedControllerId: String?
    @State private var focusedPcId: String?
    @State private var pendingForget: ForgetPcConfirmation?
    @State private var pendingUnbind: UnbindConfirmation?

    private let words = L10n.app

    private var state: HomePageState {
        homePageState(
            HomeInputs(
                slots: model.slots,
                connections: model.connections,
                discovered: model.discoveredConnections,
                surface: model.controllerGridFacts,
                pairingInFlight: model.connectionsFacts.pairingInFlight,
                connectionsFacts: model.connectionsFacts,
                micPermitted: model.micPermitted
            ),
            words: words
        )
    }

    private var forgetPresented: Binding<Bool> {
        Binding(get: { pendingForget != nil }, set: {
            if !$0 {
                pendingForget = nil
            }
        })
    }

    private var unbindPresented: Binding<Bool> {
        Binding(get: { pendingUnbind != nil }, set: {
            if !$0 {
                pendingUnbind = nil
            }
        })
    }

    var body: some View {
        let state = state
        VStack(spacing: 0) {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: DishSpace.sectionGap) {
                    controllersSection(state)
                    pcsSection(state)
                }
                .dishGridColumn()
                .padding(.bottom, DishSize.floatingClearance)
            }
            LiveTelemetryFooter()
        }
        .focusedValue(\.focusedCardTarget, focusedTarget(in: state))
        .confirmationDialog(
            forgetDialogTitle(pendingForget),
            isPresented: forgetPresented,
            titleVisibility: .visible
        ) {
            if let forget = pendingForget {
                Button(forget.confirm, role: .destructive) { confirmForget(forget.id) }
                Button(forget.cancel, role: .cancel) { pendingForget = nil }
            }
        } message: {
            if let forget = pendingForget {
                Text(forget.message)
            }
        }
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
        .onAppear { model.pageAppeared(.home) }
        .onDisappear { model.pageDisappeared(.home) }
    }

    private func controllersSection(_ state: HomePageState) -> some View {
        VStack(alignment: .leading, spacing: DishSpace.s5) {
            SectionHeader(title: state.controllersSectionTitle)
            if state.controllers.isEmpty {
                HomeEmptyControllerCard(
                    title: state.emptyController.title,
                    hint: state.emptyController.hint,
                    actionLabel: state.emptyController.action
                ) {
                    navigation.send(.openSetup(seedSlotId: nil))
                }
            } else {
                RovingCardGrid(
                    items: state.controllers,
                    rotorTitle: state.controllersSectionTitle,
                    itemName: \.name,
                    rotorLabel: \.statusSummary,
                    onOpen: { openController($0.id) },
                    onFocusChange: { id in
                        focusedControllerId = id
                        if id != nil {
                            focusedPcId = nil
                        }
                    },
                    card: { card, isCurrent in
                        let groups = controllerCardCommandGroups(card.commandSpec, words: words)
                        HomeControllerCard(
                            visual: card.visual,
                            buttonsFocusable: isCurrent,
                            onOpen: { openController(card.id) },
                            onFix: { runControllerFix(card) },
                            onKeyAction: { runControllerKeyAction(card) },
                            onConfigure: { openController(card.id) },
                            ratesContent: { colWidth in
                                HomeControllerRatesLeaf(slotId: card.id, hasMotion: card.hasMotion, columnWidth: colWidth)
                            }
                        )
                        .cardCommands(groups) { runControllerCommand($0, card: card) }
                    }
                )
            }
        }
    }

    private func pcsSection(_ state: HomePageState) -> some View {
        VStack(alignment: .leading, spacing: DishSpace.s5) {
            HStack(spacing: DishSpace.s4) {
                SectionHeader(title: state.pcsSectionTitle)
                Spacer()
                if let manageTitle = state.manageConnectionsTitle {
                    Button(manageTitle) {
                        navigation.send(.select(.connections))
                    }
                    .buttonStyle(.bordered)
                    .buttonBorderShape(.roundedRectangle(radius: DishSize.controlRadius))
                }
            }
            if state.pcs.isEmpty {
                HomeEmptyPcArea(
                    state: state,
                    openConnections: { navigation.send(.select(.connections)) },
                    openCustomConnection: { model.openCustomConnection() },
                    primeLocalNetwork: model.primeLocalNetwork
                )
            } else {
                pcsGrid(state)
            }
        }
    }

    private func pcsGrid(_ state: HomePageState) -> some View {
        RovingCardGrid(
            items: state.pcs,
            rotorTitle: state.pcsSectionTitle,
            itemName: \.name,
            rotorLabel: \.statusSummary,
            onOpen: { openPc($0.id) },
            onFocusChange: { id in
                focusedPcId = id
                if id != nil {
                    focusedControllerId = nil
                }
            },
            card: { card, isCurrent in
                let groups = pcCardCommandGroups(card.commandSpec, words: words)
                HomePcCard(
                    visual: card.visual,
                    buttonsFocusable: isCurrent,
                    onOpen: { openPc(card.id) },
                    onAction: { runPcPrimaryAction(card, model: model, navigation: navigation) }
                )
                .cardCommands(groups) {
                    runPcCommand($0, card: card, model: model, navigation: navigation) {
                        pendingForget = forgetPcConfirmation(
                            id: card.id,
                            name: card.name,
                            boundSlotNames: card.boundSlotNames,
                            words: words
                        )
                    }
                }
            }
        )
    }

    private func focusedTarget(in state: HomePageState) -> FocusedCardTarget? {
        if let id = focusedControllerId, let card = state.controllers.first(where: { $0.id == id }) {
            let groups = controllerCardCommandGroups(card.commandSpec, words: words)
            return FocusedCardTarget(id: id, kind: .controller, groups: groups, canOpen: true) {
                runControllerCommand($0, card: card)
            }
        }
        if let id = focusedPcId, let card = state.pcs.first(where: { $0.id == id }) {
            let groups = pcCardCommandGroups(card.commandSpec, words: words)
            return FocusedCardTarget(id: id, kind: .pc, groups: groups, canOpen: true) { command in
                runPcCommand(command, card: card, model: model, navigation: navigation) {
                    pendingForget = forgetPcConfirmation(
                        id: card.id,
                        name: card.name,
                        boundSlotNames: card.boundSlotNames,
                        words: words
                    )
                }
            }
        }
        return nil
    }

    private func openController(_ slotId: String) {
        navigation.send(.push(.controller(slotId: slotId)))
    }

    private func openPc(_ connectionId: String) {
        navigation.send(.push(.pcDetail(connectionId: connectionId)))
    }

    private func runControllerFix(_ card: HomeControllerCardModel) {
        switch card.commandSpec.fix {
        case .allow: model.setSlotSwitch(.mic, on: true, slotId: card.id)
        case .useDirect: _ = model.pickInputPath(slotId: card.id, .direct)
        case .checkButtons: navigation.send(.push(.checkButtons(slotId: card.id)))
        case .seeWhy, .seeAll, nil: openController(card.id)
        }
    }

    private func runControllerKeyAction(_ card: HomeControllerCardModel) {
        switch card.commandSpec.keyAction {
        case .bind, .bindElsewhere, .tryAgain: openController(card.id)
        case nil: break
        }
    }

    private func runControllerCommand(_ command: CardCommandKind, card: HomeControllerCardModel) {
        switch command {
        case .open, .seeWhy, .seeAll: openController(card.id)
        case .allow: model.setSlotSwitch(.mic, on: true, slotId: card.id)
        case .useDirect: _ = model.pickInputPath(slotId: card.id, .direct)
        case .checkButtons: navigation.send(.push(.checkButtons(slotId: card.id)))
        case .bind, .bindElsewhere, .tryAgain, .configureBinding: openController(card.id)
        case .unbind: requestUnbind(card)
        default: break
        }
    }

    private func requestUnbind(_ card: HomeControllerCardModel) {
        if card.isStreaming {
            pendingUnbind = unbindConfirmation(slotId: card.id, controllerName: card.name, pcName: card.boundPcName, words: words)
            return
        }
        let previousConnection = card.boundConnectionId
        model.unbind(slotId: card.id)
        if let previousConnection {
            let undo = DishNotification.Action(label: words.undo) {
                model.bind(slotId: card.id, connectionId: previousConnection)
            }
            notifications.info(title: words.unboundToast(card.name), action: undo, key: "unbind.\(card.id)")
        }
    }

    private func confirmUnbind(_ slotId: String) {
        pendingUnbind = nil
        model.unbind(slotId: slotId)
    }

    private func confirmForget(_ id: String) {
        pendingForget = nil
        model.forget(id)
    }
}

private struct HomeEmptyPcArea: View {
    @Environment(\.openURL) private var openURL
    let state: HomePageState
    let openConnections: () -> Void
    let openCustomConnection: () -> Void
    let primeLocalNetwork: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: DishSpace.s5) {
            banner
            VStack(alignment: .leading, spacing: DishSpace.s4) {
                HomeEmptyPcCard(
                    title: state.emptyPc.title,
                    hint: state.emptyPc.hint,
                    actionLabel: state.emptyPc.action,
                    action: openConnections
                )
                Button(state.customConnectionTitle, action: openCustomConnection)
                    .buttonStyle(.bordered)
                    .buttonBorderShape(.roundedRectangle(radius: DishSize.controlRadius))
            }
        }
    }

    @ViewBuilder
    private var banner: some View {
        switch state.emptyPcBanner {
        case let .scanning(label):
            VStack(alignment: .leading, spacing: DishSpace.s2) {
                DishBar()
                Text(label)
                    .dishFont(.detail)
                    .foregroundColor(DishTheme.muted)
            }
        case let .priming(card):
            EmptyStateCard(title: card.title, message: card.message) {
                Button(action: primeLocalNetwork) {
                    Text(card.action)
                        .foregroundColor(DishTheme.onPrimary)
                }
                .buttonStyle(.borderedProminent)
                .tint(DishTheme.primary)
                .buttonBorderShape(.roundedRectangle(radius: DishSize.controlRadius))
                Button(state.customConnectionTitle, action: openCustomConnection)
                    .buttonStyle(.bordered)
                    .buttonBorderShape(.roundedRectangle(radius: DishSize.controlRadius))
            }
        case let .denied(title, message, link):
            EmptyStateCard(title: title, message: message) {
                Button {
                    if let url = link.url {
                        openURL(url)
                    }
                } label: {
                    Text(link.title)
                        .foregroundColor(DishTheme.onPrimary)
                }
                .buttonStyle(.borderedProminent)
                .tint(DishTheme.primary)
                .buttonBorderShape(.roundedRectangle(radius: DishSize.controlRadius))
                Button(state.customConnectionTitle, action: openCustomConnection)
                    .buttonStyle(.bordered)
                    .buttonBorderShape(.roundedRectangle(radius: DishSize.controlRadius))
            }
        case .none:
            EmptyView()
        }
    }
}
