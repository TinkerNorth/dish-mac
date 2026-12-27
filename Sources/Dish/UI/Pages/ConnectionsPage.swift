// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishEngine
import SwiftUI

/// Connections: unified Satellite PCs and Moonlight hosts under `Paired` and `Found on network`
/// with page chrome owning Custom connection + Scan again, semantic blockers for Local Network
/// priming/denial, and an unboxed zero-state discovery canvas (D-84).
struct ConnectionsPage: View {

    @Environment(AppModel.self) var model
    @State private var searchQuery = ""

    private let words = L10n.app

    private var state: ConnectionsPageState {
        let inputs = ConnectionsInputs(
            connections: model.connections,
            slots: model.slots,
            facts: model.connectionsFacts,
            openPairing: model.openPairing,
            discoveredConnections: model.discoveredConnections,
            moonlightPin: model.moonlightPin,
            searchQuery: searchQuery,
            pairingOverlayVisible: model.pairingOverlayVisible,
            shellOwnsMoonlightOverlay: true,
            wakingConnectionIds: model.wakingConnectionIds,
            wakeFailedConnectionIds: model.wakeFailedConnectionIds
        )
        return connectionsPageState(inputs, words: words)
    }

    var body: some View {
        ConnectionsPageContent(state: state, searchQuery: $searchQuery)
            .onAppear { model.pageAppeared(.connections) }
            .onDisappear { model.pageDisappeared(.connections) }
    }
}

/// Isolates roving focus and inline custom-form state from `ConnectionsPage` so
/// arrow-key navigation never re-maps the paired and discovered PC grids.
private struct ConnectionsPageContent: View {

    let state: ConnectionsPageState
    @Binding var searchQuery: String

    @Environment(AppModel.self) var model
    @Environment(\.openURL) private var openURL

    @State private var addingCustom = false

    private enum InventoryAnchor { case top }

    var body: some View {
        ScrollViewReader { proxy in
            VStack(spacing: 0) {
                ConnectionsPageActionBar(
                    customTitle: state.customConnectionTitle,
                    customHelp: state.customConnectionHelp,
                    scan: state.scan,
                    searching: state.searching,
                    openCustom: { openCustomForm(proxy) },
                    scanAgain: model.scanAllConnections
                )
                .frame(maxWidth: DishSize.contentMaxGrid, alignment: .leading)
                .padding(.horizontal, DishSpace.page)
                .padding(.top, DishSpace.s5)
                .frame(maxWidth: .infinity, alignment: .leading)
                inventory
            }
        }
        .searchable(text: $searchQuery, placement: .toolbar, prompt: state.searchPrompt)
        .forgetConfirmation(state.forget, confirm: model.confirmForget, cancel: model.cancelForget)
    }

    private var inventory: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: DishSpace.sectionGap) {
                if addingCustom {
                    CustomConnectionFormCard(
                        initialChoice: .auto,
                        makeVisual: { choice, address, isSubmitting in
                            customConnectionKitVisual(choice: choice, draftAddress: address, isSubmitting: isSubmitting)
                        },
                        submit: { choice, address, udpPort in
                            await submitCustomConnectionForm(model, choice: choice, address: address, udpPort: udpPort)
                        },
                        onCancel: cancelCustomForm,
                        onSuccess: finishCustomForm
                    )
                }
                if let blocker = state.blocker {
                    ConnectionsBlockerView(
                        blocker: blocker,
                        prime: model.primeLocalNetwork,
                        openSettings: openExternalURL
                    )
                }
                if let paired = state.paired {
                    pairedSectionView(paired)
                }
                if let found = state.found {
                    foundSectionView(found)
                }
                if let zero = state.zeroCanvas {
                    ConnectionsZeroCanvasView(state: zero, openURL: openExternalURL)
                }
                if let searchEmpty = state.searchEmpty {
                    EmptyStateCard(title: searchEmpty.title, message: searchEmpty.message)
                }
                if let pairing = state.orphanOpenPairing {
                    PairingCardHost(server: pairing.server, attempt: pairing.attempt)
                }
                if let pin = state.orphanMoonlightPin {
                    MoonlightPinCard(
                        state: pin.card,
                        cancel: { model.cancelMoonlightPairing(pin.hostId) },
                        newCode: { model.newMoonlightCode(pin.hostId) }
                    )
                }
            }
            .dishGridColumn()
            .padding(.bottom, DishSize.floatingClearance)
            .id(InventoryAnchor.top)
        }
    }

    private func pairedSectionView(_ section: ConnectionsPairedSectionState) -> some View {
        VStack(alignment: .leading, spacing: DishSpace.s5) {
            SectionHeader(title: section.title)
            PcInventoryGrid(cards: section.cards, rotorTitle: section.title)
            if let pairing = section.openPairing {
                PairingCardHost(server: pairing.server, attempt: pairing.attempt)
            }
            if let pin = section.moonlightPin {
                MoonlightPinCard(
                    state: pin.card,
                    cancel: { model.cancelMoonlightPairing(pin.hostId) },
                    newCode: { model.newMoonlightCode(pin.hostId) }
                )
            }
        }
    }

    private func foundSectionView(_ section: ConnectionsFoundSectionState) -> some View {
        VStack(alignment: .leading, spacing: DishSpace.s5) {
            SectionHeader(title: section.title)
            if let emptyLine = section.emptyLine {
                HStack(spacing: DishSpace.s4) {
                    Text(emptyLine.text)
                        .dishFont(.detail)
                        .foregroundColor(DishTheme.muted)
                    Button(emptyLine.getApp) {
                        openExternalURL(emptyLine.getAppURL)
                    }
                    .buttonStyle(.link)
                    .dishFont(.detail)
                }
            } else {
                PcInventoryGrid(cards: section.cards, rotorTitle: section.title)
            }
            if let pairing = section.openPairing {
                PairingCardHost(server: pairing.server, attempt: pairing.attempt)
            }
            if let pin = section.moonlightPin {
                MoonlightPinCard(
                    state: pin.card,
                    cancel: { model.cancelMoonlightPairing(pin.hostId) },
                    newCode: { model.newMoonlightCode(pin.hostId) }
                )
            }
        }
    }

    private func openCustomForm(_ proxy: ScrollViewProxy) {
        addingCustom = true
        proxy.scrollTo(InventoryAnchor.top, anchor: .top)
    }

    private func cancelCustomForm() {
        model.cancelCustomConnection()
        addingCustom = false
    }

    private func finishCustomForm() {
        addingCustom = false
    }

    private func openExternalURL(_ url: URL?) {
        if let url {
            openURL(url)
        }
    }
}

private struct ConnectionsPageActionBar: View {
    let customTitle: String
    let customHelp: String
    let scan: ConnectionsScanAction
    let searching: String?
    let openCustom: () -> Void
    let scanAgain: () -> Void

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: DishSpace.s5) {
                progress
                commands
            }
            VStack(alignment: .leading, spacing: DishSpace.s4) {
                commands
                progress
            }
        }
    }

    @ViewBuilder private var progress: some View {
        if let searching {
            DiscoveryProgress(label: searching)
        }
    }

    private var commands: some View {
        HStack(spacing: DishSpace.s4) {
            Spacer(minLength: 0)
            Button(action: openCustom) {
                HStack(spacing: DishSpace.s2) {
                    Image(systemName: "plus")
                    Text(customTitle)
                }
            }
            .buttonStyle(.bordered)
            .buttonBorderShape(.roundedRectangle(radius: DishSize.controlRadius))
            .help(customHelp)

            Button(action: scanAgain) {
                HStack(spacing: DishSpace.s2) {
                    Image(systemName: "arrow.clockwise")
                    Text(scan.title)
                }
            }
            .buttonStyle(.bordered)
            .buttonBorderShape(.roundedRectangle(radius: DishSize.controlRadius))
            .help(scan.help)
            .disabled(!scan.enabled)
        }
    }
}

private struct ConnectionsBlockerView: View {
    let blocker: ConnectionsBlocker
    let prime: () -> Void
    let openSettings: (URL?) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: DishSpace.s5) {
            HStack(alignment: .top, spacing: DishSpace.s4) {
                StatusDot(color: blocker.tone)
                    .padding(.top, DishSpace.s2)
                VStack(alignment: .leading, spacing: DishSpace.s2) {
                    Text(title)
                        .dishFont(.body)
                        .foregroundColor(DishTheme.onSurface)
                    Text(message)
                        .dishFont(.detail)
                        .foregroundColor(DishTheme.muted)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            actionButton
        }
        .padding(DishSpace.s6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(DishTheme.surface)
        .overlay(
            RoundedRectangle(cornerRadius: DishSize.cardRadius, style: .continuous)
                .stroke(blocker.tone, lineWidth: DishSize.hairline)
        )
        .clipShape(RoundedRectangle(cornerRadius: DishSize.cardRadius, style: .continuous))
    }

    private var title: String {
        switch blocker {
        case let .priming(title, _, _, _), let .denied(title, _, _, _): title
        }
    }

    private var message: String {
        switch blocker {
        case let .priming(_, message, _, _), let .denied(_, message, _, _): message
        }
    }

    @ViewBuilder
    private var actionButton: some View {
        switch blocker {
        case let .priming(_, _, action, _):
            Button(action: prime) {
                Text(action)
                    .foregroundColor(DishTheme.onPrimary)
            }
            .buttonStyle(.borderedProminent)
            .tint(DishTheme.primary)
            .buttonBorderShape(.roundedRectangle(radius: DishSize.controlRadius))
        case let .denied(_, _, link, _):
            Button {
                openSettings(link.url)
            } label: {
                Text(link.title)
                    .foregroundColor(DishTheme.onPrimary)
            }
            .buttonStyle(.borderedProminent)
            .tint(DishTheme.primary)
            .buttonBorderShape(.roundedRectangle(radius: DishSize.controlRadius))
        }
    }
}

private struct ConnectionsZeroCanvasView: View {
    let state: ConnectionsZeroCanvasState
    let openURL: (URL?) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: DishSpace.s5) {
            BrandIcon(kind: .satellite, state: .default, size: DishSize.welcomeMark)
            VStack(alignment: .leading, spacing: DishSpace.s2) {
                if let title = state.title {
                    Text(title)
                        .dishFont(.title3)
                        .foregroundColor(DishTheme.onSurface)
                }
                Text(state.message)
                    .dishFont(.detail)
                    .foregroundColor(DishTheme.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Button {
                openURL(state.getAppURL)
            } label: {
                HStack(spacing: DishSpace.s1) {
                    Text(state.getApp)
                    Image(systemName: "arrow.up.right.square")
                }
            }
            .buttonStyle(.link)
            .dishFont(.detail)
        }
        .padding(.vertical, DishSpace.s6)
        .frame(maxWidth: DishSize.contentMaxReading, alignment: .leading)
    }
}

/// Shared PC actions, live readouts and keyboard focus on Home and Connections.
struct PcInventoryGrid: View {
    let cards: [HomePcCardModel]
    let rotorTitle: String
    @Environment(AppModel.self) private var model
    @Environment(NavigationStore.self) private var navigation
    @State private var focusedPcId: String?
    private let words = L10n.app

    var body: some View {
        RovingCardGrid(
            items: cards,
            rotorTitle: rotorTitle,
            itemName: \.name,
            rotorLabel: \.statusSummary,
            onOpen: { openPc($0.id) },
            onFocusChange: { focusedPcId = $0 },
            card: { card, isCurrent in
                let groups = pcCardCommandGroups(card.commandSpec, words: words)
                HomePcCard(
                    visual: card.visual,
                    buttonsFocusable: isCurrent,
                    onOpen: { openPc(card.id) },
                    onAction: { runPcPrimaryAction(card, model: model, navigation: navigation) },
                    sessionValueContent: {
                        PcCardSessionValueLeaf(connectionId: card.id, context: card.sessionLiveContext)
                    }
                )
                .cardCommands(groups) {
                    runPcCommand($0, card: card, model: model, navigation: navigation) {
                        model.requestForget(card.id)
                    }
                }
            }
        )
        .focusedValue(\.focusedCardTarget, focusedTarget)
    }

    private var focusedTarget: FocusedCardTarget? {
        guard let id = focusedPcId,
              let card = cards.first(where: { $0.id == id }) else
        {
            return nil
        }
        let groups = pcCardCommandGroups(card.commandSpec, words: words)
        return FocusedCardTarget(
            id: id,
            kind: .pc,
            groups: groups,
            canOpen: true,
            copyableText: card.copyableText
        ) { command in
            runPcCommand(command, card: card, model: model, navigation: navigation) {
                model.requestForget(card.id)
            }
        }
    }

    private func openPc(_ connectionId: String) {
        navigation.send(.push(.pcDetail(connectionId: connectionId)))
    }
}
