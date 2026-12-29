// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishEngine
import SwiftUI

/// Home reuses both inventories with the applied and waiting routes above them.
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
                pcFacts: model.connectionsFacts,
                micPermitted: model.micPermitted,
                rejected: model.bindingFacts.rejected,
                screenSnapshots: model.screenSnapshots,
                rememberedScreenGrants: model.rememberedScreenGrants,
                sessionVisiblePlayIds: model.sessionVisiblePlayIds,
                playWindowOpenConnectionId: model.playWindowOpenConnectionId,
                heldScreenViewerTagHex: model.heldScreenViewerTagHex,
                wakingConnectionIds: model.wakingConnectionIds,
                wakeFailedConnectionIds: model.wakeFailedConnectionIds,
                selectedPlayDestinations: model.selectedPlayDestinations
            ),
            words: words
        )
    }

    var body: some View {
        HomePageContent(state: state)
            .onAppear { model.pageAppeared(.home) }
            .onDisappear {
                model.cancelPendingPlayTilePress()
                model.pageDisappeared(.home)
            }
    }
}

/// Isolates roving focus and confirmation dialog state from `HomePage` so arrow-key
/// navigation updates `@FocusedValue` without re-mapping the Bindings grid.
private struct HomePageContent: View {

    let state: HomePageState

    @Environment(AppModel.self) var model
    @Environment(NavigationStore.self) var navigation
    @Environment(DishNotificationCenter.self) var notifications

    @State private var focusedPlayId: String?
    @State private var focusedBindingId: String?
    @State private var pendingUnbind: UnbindConfirmation?

    private let words = L10n.app

    private var unbindPresented: Binding<Bool> {
        Binding(
            get: { pendingUnbind != nil },
            set: {
                if !$0 {
                    pendingUnbind = nil
                }
            }
        )
    }

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: DishSpace.sectionGap) {
                    if !state.playCards.isEmpty {
                        playSection
                    }
                    if state.addBindingTitle == nil {
                        HomeEmptyBindingCard(
                            title: state.emptyBinding.title,
                            hint: state.emptyBinding.hint,
                            actionLabel: state.emptyBinding.action,
                            action: addBinding
                        )
                    }
                    if !state.bindings.isEmpty {
                        bindingsSection
                    }
                    if !state.controllers.isEmpty {
                        VStack(alignment: .leading, spacing: DishSpace.s5) {
                            SectionHeader(title: state.controllersTitle)
                            ControllerInventoryGrid(tiles: state.controllers, rotorTitle: state.controllersTitle)
                        }
                    }
                    if !state.connections.isEmpty {
                        VStack(alignment: .leading, spacing: DishSpace.s5) {
                            SectionHeader(title: state.connectionsTitle)
                            PcInventoryGrid(cards: state.connections, rotorTitle: state.connectionsTitle)
                        }
                    }
                }
                .dishGridColumn()
                .padding(.bottom, DishSize.floatingClearance)
            }
            LiveTelemetryFooter()
        }
        .toolbar {
            if let title = state.addBindingTitle {
                ToolbarItem(placement: .primaryAction) {
                    Button(action: addBinding) {
                        ViewThatFits(in: .horizontal) {
                            Label(title, systemImage: "plus").labelStyle(.titleAndIcon).fixedSize()
                            Image(systemName: "plus")
                        }
                    }
                    .help(title)
                    .accessibilityLabel(title)
                }
            }
        }
        .forgetConfirmation(state.forget, confirm: model.confirmForget, cancel: model.cancelForget)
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

    private func addBinding() {
        navigation.send(.openSetup(seedSlotId: nil))
    }

    private var playSection: some View {
        VStack(alignment: .leading, spacing: DishSpace.s5) {
            SectionHeader(title: state.playSectionTitle)
            RovingCardGrid(
                items: state.playCards,
                rotorTitle: state.playSectionTitle,
                itemName: \.name,
                rotorLabel: \.statusSummary,
                onOpen: { openPcScreenAndSound($0.id) },
                onFocusChange: { focusedPlayId = $0 },
                card: { card, isCurrent in
                    let groups = playCardCommandGroups(card.commandSpec, words: words)
                    HomePlayCard(
                        visual: card.visual,
                        buttonsFocusable: isCurrent,
                        onOpenPc: { openPcScreenAndSound(card.id) },
                        onSelectTile: { handlePlayTile(card, tile: $0) },
                        onToggleSoundHere: { togglePlaySoundHere(card) },
                        onStop: { stopPlayCard(card) },
                        onPcFix: { runPlayPcFix(card) },
                        tileArtwork: { tile in
                            PlayTileArtOverlay(connectionId: card.id, tile: tile)
                        },
                        headerAccessory: {
                            if let accessory = card.destinationAccessory {
                                HomePlayCardAccessoryView(
                                    accessory: accessory,
                                    buttonsFocusable: isCurrent,
                                    onTargetsPollingChanged: { model.setScreenTargetsPolling($0, for: card.id) },
                                    onSelectDestination: { model.selectPlayDestination($0, for: card.id) },
                                    onRefreshDestinations: { model.setScreenTargetsPolling(true, for: card.id) },
                                    castActions: castCompanionActions(for: card, accessory: accessory)
                                )
                            }
                        }
                    )
                    .cardCommands(groups) { command in
                        runPlayCommand(command, card: card)
                    }
                }
            )
            .focusedValue(\.focusedCardTarget, focusedPlayTarget)
        }
    }

    private var focusedPlayTarget: FocusedCardTarget? {
        guard let id = focusedPlayId, let card = state.playCards.first(where: { $0.id == id }) else { return nil }
        let groups = playCardCommandGroups(card.commandSpec, words: words)
        return FocusedCardTarget(
            id: id,
            kind: .play,
            groups: groups,
            canOpen: true,
            copyableText: card.copyableText
        ) { command in
            runPlayCommand(command, card: card)
        }
    }

    private func openPcScreenAndSound(_ connectionId: String) {
        navigation.send(.push(.pcDetail(connectionId: connectionId, scrollToScreen: true)))
    }

    private func handlePlayTile(_ card: HomePlayCardModel, tile: PlayAppTileVisual) {
        if tile.isAllApps {
            navigation.send(.push(.appLibrary(connectionId: card.id)))
        } else {
            model.playApp(connectionId: card.id, appId: tile.id)
        }
    }

    private func togglePlaySoundHere(_ card: HomePlayCardModel) {
        if card.soundHereIsOn {
            model.setScreenSoundWithScreen(connectionId: card.id)
        } else {
            model.setScreenSoundHere(connectionId: card.id)
        }
    }

    private func stopPlayCard(_ card: HomePlayCardModel) {
        model.stopScreen(connectionId: card.id, alsoStopSoundHere: card.stopAlsoStopsSoundAlone)
    }

    private func castCompanionActions(
        for card: HomePlayCardModel,
        accessory: PlayCardDestinationAccessory
    ) -> CastCompanionActions {
        CastCompanionActions(
            onPullHere: { model.showScreenHere(connectionId: card.id) },
            onSelectAudio: { choice in
                switch choice {
                case .thisMac: model.setScreenSoundHere(connectionId: card.id)
                case .tvSpeakers: model.setScreenSoundWithScreen(connectionId: card.id)
                }
            },
            onSelectOverlayMode: { model.setCastOverlay(connectionId: card.id, mode: $0) },
            onSwitchApp: { model.playApp(connectionId: card.id, appId: $0.id) },
            onStopTvStream: { model.stopScreen(connectionId: card.id, alsoStopSoundHere: false) },
            onCloseApp: {
                if let appId = accessory.castCurrentAppId {
                    model.closeScreenApp(
                        connectionId: card.id,
                        appId: appId,
                        appName: accessory.castCurrentAppName
                    )
                }
            }
        )
    }

    private func runPlayPcFix(_ card: HomePlayCardModel) {
        switch card.commandSpec.pcFix {
        case .pair, .pairAgain: model.pairConnection(card.id)
        case .connect, .reconnect, .reconnectNow, .tryAgain: model.reconnect(card.id)
        case .wakePc: model.wakePc(connectionId: card.id)
        case .cancel:
            model.cancelConnectionPairing(card.id)
            model.disconnect(card.id)
        case .howToUpdate, .updateDish: navigation.send(.select(.settings))
        case nil: break
        }
    }

    private func runPlayCommand(_ command: CardCommandKind, card: HomePlayCardModel) {
        switch command {
        case .open: openPcScreenAndSound(card.id)
        case .showHere: model.showScreenHere(connectionId: card.id)
        case .soundHere: model.setScreenSoundHere(connectionId: card.id)
        case .soundWithScreen: model.setScreenSoundWithScreen(connectionId: card.id)
        case .stopScreen: stopPlayCard(card)
        case .pair, .pairAgain: model.pairConnection(card.id)
        case .connect, .reconnect, .reconnectNow, .pcTryAgain: model.reconnect(card.id)
        case .wakePc: model.wakePc(connectionId: card.id)
        case .cancel:
            model.cancelConnectionPairing(card.id)
            model.disconnect(card.id)
        case .howToUpdate, .updateDish: navigation.send(.select(.settings))
        default: break
        }
    }

    private var bindingsSection: some View {
        VStack(alignment: .leading, spacing: DishSpace.s5) {
            SectionHeader(title: state.bindingsSectionTitle)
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
            .focusedValue(\.focusedCardTarget, focusedTarget)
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
