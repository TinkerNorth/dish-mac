// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishEngine
import SwiftUI

/// Live scanning empty-state card with labelled DishBar and actions (shared by Setup Destination and Moonlight deep link).
struct LookingCard: View {

    @Environment(\.openURL) private var openURL
    let state: LookingForPcsState
    let custom: () -> Void
    let scan: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: DishSpace.s4) {
            DishBar().accessibilityHidden(true)
            EmptyStateCard(title: state.title, message: state.message) {
                Button {
                    open(state.getAppURL)
                } label: {
                    HStack(spacing: DishSpace.s2) {
                        Text(state.getApp)
                        Image(systemName: "arrow.up.right.square")
                    }
                }
                .buttonStyle(.bordered)
                .buttonBorderShape(.roundedRectangle(radius: DishSize.controlRadius))
                Button(state.customAction, action: custom)
                    .buttonStyle(.bordered)
                    .buttonBorderShape(.roundedRectangle(radius: DishSize.controlRadius))
                Button(state.scanAction, action: scan)
                    .buttonStyle(.bordered)
                    .buttonBorderShape(.roundedRectangle(radius: DishSize.controlRadius))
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
            .buttonStyle(.bordered)
            .buttonBorderShape(.roundedRectangle(radius: DishSize.controlRadius))
            Button(state.secondary, action: secondary)
                .buttonStyle(.bordered)
                .buttonBorderShape(.roundedRectangle(radius: DishSize.controlRadius))
            if let customTitle = state.customAction, let custom {
                Button(customTitle, action: custom)
                    .buttonStyle(.bordered)
                    .buttonBorderShape(.roundedRectangle(radius: DishSize.controlRadius))
            }
            if let link = state.settings {
                Button {
                    open(link.url)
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
            Button(action: prime) {
                Text(state.action)
                    .foregroundColor(DishTheme.onPrimary)
            }
            .buttonStyle(.borderedProminent)
            .tint(DishTheme.primary)
            .buttonBorderShape(.roundedRectangle(radius: DishSize.controlRadius))
            if let customTitle = state.customAction, let custom {
                Button(customTitle, action: custom)
                    .buttonStyle(.bordered)
                    .buttonBorderShape(.roundedRectangle(radius: DishSize.controlRadius))
            }
        }
    }
}

/// A satellite the sweep heard that nothing remembers yet; its pairing card
/// opens under it (used in Setup Destination).
struct FoundRow: View {

    @Environment(ConnectionsStore.self) var connectionsStore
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
                Button(action: pair) {
                    Text(state.pairTitle)
                        .foregroundColor(DishTheme.onPrimary)
                }
                .buttonStyle(.borderedProminent)
                .tint(DishTheme.primary)
                .buttonBorderShape(.roundedRectangle(radius: DishSize.controlRadius))
                .disabled(!state.pairEnabled)
            }
            if let pairing = state.pairing {
                PairingCardHost(server: pairing.server, attempt: pairing.attempt)
            }
        }
        .settingsCard()
    }

    private func pair() {
        connectionsStore.beginPairing(serverId: state.id)
    }
}
