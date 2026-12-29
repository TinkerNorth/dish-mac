// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishEngine
import SwiftUI

/// Home reuses both inventories with the applied and waiting routes above them.
struct HomePage: View {

    @Environment(ControllersStore.self) var controllers
    @Environment(ConnectionsStore.self) var connections
    @Environment(PlaySessionStore.self) var playSession
    @Environment(SettingsStore.self) var settingsStore

    private let words = L10n.app

    private var state: HomePageState {
        homePageState(
            HomeInputs(
                slots: controllers.slots,
                offlineSlots: controllers.offlineSlots,
                connections: connections.connections,
                surface: controllers.gridFacts,
                pcFacts: connections.facts,
                micPermitted: controllers.micPermitted,
                rejected: controllers.bindingFacts.rejected,
                screenSnapshots: playSession.snapshots,
                rememberedScreenGrants: playSession.rememberedGrants,
                sessionVisiblePlayIds: playSession.sessionVisiblePlayIds,
                playWindowOpenConnectionId: playSession.openConnectionId,
                heldScreenViewerTagHex: playSession.heldViewerTagHex,
                wakingConnectionIds: connections.wake.wakingIds,
                wakeFailedConnectionIds: connections.wake.failedIds,
                selectedPlayDestinations: playSession.overlay.selectedDestinations
            ),
            words: words
        )
    }

    var body: some View {
        HomePageContent(state: state)
            .onAppear { settingsStore.pageAppeared(.home) }
            .onDisappear {
                playSession.performPlay(.cancelPendingTilePress)
                settingsStore.pageDisappeared(.home)
            }
    }
}

/// Isolates roving focus and confirmation dialog state from `HomePage` so arrow-key
/// navigation updates `@FocusedValue` without re-mapping the Bindings grid.
private struct HomePageContent: View {

    let state: HomePageState

    @Environment(ControllersStore.self) var controllers
    @Environment(ConnectionsStore.self) var connections
    @Environment(PlaySessionStore.self) var playSession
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
        .forgetConfirmation(
            state.forget,
            confirm: { connections.perform(.confirmForget) },
            cancel: { connections.perform(.cancelForget) }
        )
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
                                    onTargetsPollingChanged: {
                                        playSession.performPlay(.setTargetsPolling(connectionId: $0 ? card.id : nil))
                                    },
                                    onSelectDestination: {
                                        playSession.performPlay(.selectDestination(targetId: $0, connectionId: card.id))
                                    },
                                    onRefreshDestinations: {
                                        playSession.performPlay(.setTargetsPolling(connectionId: card.id))
                                    },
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
            playSession.performPlay(.playApp(connectionId: card.id, appId: tile.id))
        }
    }

    private func togglePlaySoundHere(_ card: HomePlayCardModel) {
        if card.soundHereIsOn {
            playSession.performPlay(.setSoundWithScreen(connectionId: card.id))
        } else {
            playSession.performPlay(.setSoundHere(connectionId: card.id))
        }
    }

    private func stopPlayCard(_ card: HomePlayCardModel) {
        playSession.performPlay(.stop(connectionId: card.id, alsoStopSoundHere: card.stopAlsoStopsSoundAlone))
    }

    private func castCompanionActions(
        for card: HomePlayCardModel,
        accessory: PlayCardDestinationAccessory
    ) -> CastCompanionActions {
        CastCompanionActions(
            onPullHere: { playSession.performPlay(.showHere(connectionId: card.id)) },
            onSelectAudio: { choice in
                switch choice {
                case .thisMac: playSession.performPlay(.setSoundHere(connectionId: card.id))
                case .tvSpeakers: playSession.performPlay(.setSoundWithScreen(connectionId: card.id))
                }
            },
            onSelectOverlayMode: { playSession.performPlay(.setCastOverlay(connectionId: card.id, mode: $0)) },
            onSwitchApp: { playSession.performPlay(.playApp(connectionId: card.id, appId: $0.id)) },
            onStopTvStream: { playSession.performPlay(.stop(connectionId: card.id, alsoStopSoundHere: false)) },
            onCloseApp: {
                if let appId = accessory.castCurrentAppId {
                    playSession.performPlay(.closeApp(
                        connectionId: card.id,
                        appId: appId,
                        appName: accessory.castCurrentAppName
                    ))
                }
            }
        )
    }

    private func runPlayPcFix(_ card: HomePlayCardModel) {
        switch card.commandSpec.pcFix {
        case .pair, .pairAgain: connections.perform(.pair(card.id))
        case .connect, .reconnect, .reconnectNow, .tryAgain: connections.perform(.reconnect(card.id))
        case .wakePc: connections.perform(.wake(card.id))
        case .cancel:
            connections.perform(.cancelConnectionPairing(card.id))
            connections.perform(.disconnect(card.id))
        case .howToUpdate, .updateDish: navigation.send(.select(.settings))
        case nil: break
        }
    }

    private func runPlayCommand(_ command: CardCommandKind, card: HomePlayCardModel) {
        switch command {
        case .open: openPcScreenAndSound(card.id)
        case .showHere: playSession.performPlay(.showHere(connectionId: card.id))
        case .soundHere: playSession.performPlay(.setSoundHere(connectionId: card.id))
        case .soundWithScreen: playSession.performPlay(.setSoundWithScreen(connectionId: card.id))
        case .stopScreen: stopPlayCard(card)
        case .pair, .pairAgain: connections.perform(.pair(card.id))
        case .connect, .reconnect, .reconnectNow, .pcTryAgain: connections.perform(.reconnect(card.id))
        case .wakePc: connections.perform(.wake(card.id))
        case .cancel:
            connections.perform(.cancelConnectionPairing(card.id))
            connections.perform(.disconnect(card.id))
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
                        runBindingCommand(
                            $0,
                            card: card,
                            controllers: controllers,
                            connections: connections,
                            navigation: navigation
                        ) {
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
            runBindingCommand(
                command,
                card: card,
                controllers: controllers,
                connections: connections,
                navigation: navigation
            ) {
                requestUnbind(card)
            }
        }
    }

    private func openBinding(_ slotId: String) {
        navigation.send(.push(.editBinding(slotId: slotId, preselectedConnectionId: nil)))
    }

    private func requestUnbind(_ card: HomeBindingCardModel) {
        pendingUnbind = performBindingUnbind(card, controllers: controllers, notifications: notifications, words: words)
    }

    private func confirmUnbind(_ slotId: String) {
        pendingUnbind = nil
        controllers.unbind(slotId: slotId)
    }
}
