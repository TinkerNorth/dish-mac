// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishEngine
import SwiftUI

/// Connections: the inventory of satellites. Continuous discovery keeps
/// FOUND current while foregrounded; an inline Custom connection card at the top
/// supports both Satellite and Moonlight. Forget asks first.
struct ConnectionsPage: View {

    @Environment(AppModel.self) var model
    @Environment(NavigationStore.self) var navigation
    @State private var addingCustom = false

    private var state: ConnectionsPageState {
        let inputs = ConnectionsInputs(
            connections: model.connections,
            slots: model.slots,
            facts: model.connectionsFacts,
            openPairing: model.openPairing
        )
        return connectionsPageState(inputs)
    }

    var body: some View {
        let state = state
        ScrollView {
            LazyVStack(alignment: .leading, spacing: DishSpace.s8) {
                ScanHeader(
                    title: state.foundTitle,
                    scanTitle: state.scan.title,
                    scanEnabled: state.scan.enabled,
                    scanning: state.scan.showsBar,
                    statusLabel: state.scan.statusLabel,
                    scan: model.startScan,
                    extra: ScanHeader.Extra(title: state.customConnectionTitle, action: openCustomForm)
                )
                if addingCustom {
                    CustomConnectionFormCard(
                        initialIsMoonlight: false,
                        makeVisual: { isMoonlight, address, isSubmitting in
                            customConnectionKitVisual(isMoonlight: isMoonlight, draftAddress: address, isSubmitting: isSubmitting)
                        },
                        submit: { isMoonlight, address, udpPort in
                            await submitCustomConnectionForm(model, isMoonlight: isMoonlight, address: address, udpPort: udpPort)
                        },
                        onCancel: closeCustomForm,
                        onSuccess: closeCustomForm
                    )
                }
                FoundSection(state: state.found, openCustom: openCustomForm)
                DoorRow(state: state.moonlightDoor, open: openMoonlightHosts)
                SectionHeader(title: state.pairedTitle)
                PairedSection(state: state.paired)
            }
            .dishGridColumn()
            .padding(.bottom, DishSize.floatingClearance)
        }
        .forgetConfirmation(state.forget, confirm: model.confirmForget, cancel: model.cancelForget)
        .onAppear { model.pageAppeared(.connections) }
        .onDisappear { model.pageDisappeared(.connections) }
    }

    private func openMoonlightHosts() {
        navigation.send(.push(.moonlightHosts))
    }

    private func openCustomForm() {
        addingCustom = true
    }

    private func closeCustomForm() {
        addingCustom = false
    }
}

/// FOUND: the sweep's empty states, or a row per satellite it heard.
private struct FoundSection: View {

    @Environment(AppModel.self) var model
    let state: FoundSectionState
    let openCustom: () -> Void

    var body: some View {
        switch state {
        case let .priming(card):
            PrimingCard(state: card, prime: model.primeLocalNetwork, custom: openCustom)
        case let .looking(looking):
            LookingCard(state: looking, custom: openCustom, scan: model.startScan)
        case let .nothing(nothing):
            NothingFoundCard(state: nothing, secondary: model.startScan, custom: openCustom)
        case let .rows(rows):
            ForEach(rows) { row in
                FoundRow(state: row)
            }
        }
    }
}

/// Live scanning empty-state card with labelled DishBar and actions (D-83.3).
struct LookingCard: View {

    @Environment(\.openURL) private var openURL
    let state: LookingForPcsState
    let custom: () -> Void
    let scan: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: DishSpace.s4) {
            DishBar()
            EmptyStateCard(title: state.title, message: state.message) {
                Button {
                    open(state.getAppURL)
                } label: {
                    HStack(spacing: DishSpace.s2) {
                        Text(state.getApp)
                        Image(systemName: "arrow.up.right.square")
                    }
                }
                .buttonStyle(DishOutlinedButtonStyle())
                Button(state.customAction, action: custom)
                    .buttonStyle(DishOutlinedButtonStyle())
                Button(state.scanAction, action: scan)
                    .buttonStyle(DishOutlinedButtonStyle())
                    .disabled(!state.scanEnabled)
            }
        }
    }

    private func open(_ url: URL?) {
        if let url {
            openURL(url)
        }
    }
}

/// An empty list after a sweep, with its ways forward: the app to install,
/// the page's own second action, Custom connection, and System Settings once macOS refused.
struct NothingFoundCard: View {

    @Environment(\.openURL) private var openURL
    let state: NothingFoundState
    let secondary: () -> Void
    var custom: (() -> Void)?

    var body: some View {
        EmptyStateCard(title: state.card.title, message: state.card.message, hint: state.card.hint) {
            Button {
                open(state.getAppURL)
            } label: {
                HStack(spacing: DishSpace.s2) {
                    Text(state.getApp)
                    Image(systemName: "arrow.up.right.square")
                }
            }
            .buttonStyle(DishOutlinedButtonStyle())
            Button(state.secondary, action: secondary)
                .buttonStyle(DishOutlinedButtonStyle())
            if let customTitle = state.customAction, let custom {
                Button(customTitle, action: custom)
                    .buttonStyle(DishOutlinedButtonStyle())
            }
            if let link = state.settings {
                Button(link.title) { open(link.url) }
                    .buttonStyle(DishOutlinedButtonStyle())
            }
        }
    }

    private func open(_ url: URL?) {
        if let url {
            openURL(url)
        }
    }
}

/// Why macOS is about to ask, before the first scan ever; Continue runs
/// the scan that makes it ask alongside a Custom connection escape hatch.
struct PrimingCard: View {
    let state: PrimingCardState
    let prime: () -> Void
    var custom: (() -> Void)?

    var body: some View {
        EmptyStateCard(title: state.title, message: state.message) {
            Button(state.action, action: prime)
                .buttonStyle(DishOutlinedButtonStyle())
            if let customTitle = state.customAction, let custom {
                Button(customTitle, action: custom)
                    .buttonStyle(DishOutlinedButtonStyle())
            }
        }
    }
}

/// A satellite the sweep heard that nothing remembers yet; its pairing card
/// opens under it.
struct FoundRow: View {

    @Environment(AppModel.self) var model
    let state: FoundRowState

    var body: some View {
        VStack(alignment: .leading, spacing: DishSpace.s5) {
            HStack(spacing: DishSpace.s5) {
                BrandIcon(kind: .satellite, state: .default, size: ConnectionRowParts.glyphSize)
                StatusDot(color: DishTheme.muted)
                Text(state.title)
                    .dishFont(.body)
                    .foregroundColor(DishTheme.onSurface)
                    .lineLimit(1)
                Spacer()
                Text(state.detail)
                    .dishFont(.monoDetail)
                    .foregroundColor(DishTheme.muted)
                    .lineLimit(1)
                ChipRow(chips: state.chips)
                Button(state.pairTitle, action: pair)
                    .buttonStyle(DishOutlinedButtonStyle())
                    .disabled(!state.pairEnabled)
            }
            if let pairing = state.pairing {
                PairingCardHost(server: pairing.server, attempt: pairing.attempt)
            }
        }
        .settingsCard()
    }

    private func pair() {
        model.beginPairing(serverId: state.id)
    }
}

/// A labelled doorway to another page.
private struct DoorRow: View {
    let state: DoorRowState
    let open: () -> Void

    var body: some View {
        Button(action: open) {
            HStack {
                RowText(title: state.title, detail: state.subtitle)
                Spacer()
                Image(systemName: "chevron.right")
                    .dishFont(.body)
                    .foregroundColor(DishTheme.muted)
            }
            .contentShape(Rectangle())
            .settingsCard()
        }
        .buttonStyle(DishWashButtonStyle())
    }
}
