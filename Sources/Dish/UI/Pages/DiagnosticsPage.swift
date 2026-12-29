// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishEngine
import SwiftUI

/// Diagnostics: what the app sees right now. Each satellite session's own
/// account of itself, each controller down to the wire, and the flight
/// recorder. Scoped leaf sections isolate `@Observable` updates so neither
/// `DiagnosticsPage` nor sibling sections invalidate on unrelated ticks (D-82).
struct DiagnosticsPage: View {

    @Environment(SettingsStore.self) var settingsStore
    @Environment(NavigationStore.self) var navigation
    @State private var searchQuery = ""

    private let words = L10n.app

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: DishSpace.s8) {
                Text(words.diagnosticsDetail)
                    .dishFont(.detail)
                    .foregroundColor(DishTheme.muted)
                    .fixedSize(horizontal: false, vertical: true)
                DiagnosticsMailSection()
                DiagnosticsControllerDbSection(inspect: inspect)
                DiagnosticsHostsSection(inspect: inspect)
                DiagnosticsPadsSection(inspect: inspect)
                DiagnosticsOtherDevicesSection(inspect: inspect, helpSupport: helpSupport)
                DiagnosticsEventsSection(searchQuery: searchQuery)
            }
            .dishReadingColumn()
            .padding(.bottom, DishSize.floatingClearance)
        }
        .searchable(text: $searchQuery, placement: .toolbar, prompt: words.searchEventsPrompt)
        .onAppear { settingsStore.pageAppeared(.diagnostics) }
        .onDisappear { settingsStore.pageDisappeared(.diagnostics) }
    }

    private func inspect(_ slotId: String) {
        navigation.send(.push(.inspector(slotId: slotId)))
    }

    private func helpSupport(_ deviceKey: String) {
        navigation.send(.push(.helpSupport(deviceKey: deviceKey)))
    }
}

private struct DiagnosticsControllerDbSection: View {
    @Environment(DiagnosticsStore.self) var diagnosticsStore
    let inspect: (String) -> Void
    private let words = L10n.app

    var body: some View {
        let card = diagnosticsControllerDbCard(diagnosticsStore.controllerDbFacts, words: words)
        DiagnosticsCardsGroup(title: words.controllerDatabase, cards: .cards([card]), inspect: inspect)
    }
}

private struct DiagnosticsHostsSection: View {
    @Environment(DiagnosticsStore.self) var diagnosticsStore
    let inspect: (String) -> Void
    private let words = L10n.app

    var body: some View {
        let cards = diagnosticsHostCards(diagnosticsStore.snapshot.hosts, words: words)
        DiagnosticsCardsGroup(title: words.hosts, cards: cards, inspect: inspect)
    }
}

private struct DiagnosticsPadsSection: View {
    @Environment(DiagnosticsStore.self) var diagnosticsStore
    let inspect: (String) -> Void
    private let words = L10n.app

    var body: some View {
        let cards = diagnosticsPadCards(diagnosticsStore.snapshot, words: words)
        DiagnosticsCardsGroup(title: words.controllers, cards: cards, inspect: inspect)
    }
}

private struct DiagnosticsOtherDevicesSection: View {
    @Environment(DiagnosticsStore.self) var diagnosticsStore
    let inspect: (String) -> Void
    let helpSupport: (String) -> Void
    private let words = L10n.app

    var body: some View {
        let others = otherInputDevicesState(diagnosticsStore.snapshot.inputDevices, words: words)
        if let others {
            VStack(alignment: .leading, spacing: DishSpace.s4) {
                SectionHeader(title: others.title)
                Text(others.note)
                    .dishFont(.detail)
                    .foregroundColor(DishTheme.muted)
                    .fixedSize(horizontal: false, vertical: true)
                ForEach(others.cards) { card in
                    DiagnosticsCard(state: card, inspectLabel: words.inspectInput, inspect: inspect)
                    if let key = card.supportKey {
                        Button(words.helpSupportThisController) { helpSupport(key) }
                            .buttonStyle(.bordered)
                            .buttonBorderShape(.roundedRectangle(radius: DishSize.controlRadius))
                    }
                }
            }
        }
    }
}

private struct DiagnosticsEventsSection: View {
    @Environment(DiagnosticsStore.self) var diagnosticsStore
    @Environment(\.pasteboard) private var pasteboard
    let searchQuery: String
    @State private var copied = false
    private let words = L10n.app

    var body: some View {
        let viewState = diagnosticsEventsViewState(diagnosticsStore.events, query: searchQuery, words: words)
        LazyVStack(alignment: .leading, spacing: DishSpace.s3) {
            HStack(spacing: DishSpace.s5) {
                SectionHeader(title: words.events)
                Spacer()
                if copied {
                    Text(words.eventsCopied)
                        .dishFont(.caption)
                        .foregroundColor(DishTheme.success)
                }
                Button(words.copy) {
                    pasteboard.copy(viewState.transcript)
                    copied = true
                }
                .buttonStyle(.bordered)
                .buttonBorderShape(.roundedRectangle(radius: DishSize.controlRadius))
                .disabled(!viewState.canCopy)
            }
            if let note = viewState.emptySearchNote {
                Text(note)
                    .dishFont(.detail)
                    .foregroundColor(DishTheme.muted)
            }
            ForEach(viewState.lines) { event in
                Text(event.text)
                    .dishFont(.mono)
                    .foregroundColor(DishTheme.onSurface)
                    .textSelection(.enabled)
            }
        }
    }
}

private struct DiagnosticsCardsGroup: View {
    let title: String
    let cards: DiagnosticsCards
    let inspect: (String) -> Void
    private let words = L10n.app

    var body: some View {
        VStack(alignment: .leading, spacing: DishSpace.s4) {
            SectionHeader(title: title)
            switch cards {
            case let .empty(note):
                Text(note)
                    .dishFont(.detail)
                    .foregroundColor(DishTheme.muted)
                    .fixedSize(horizontal: false, vertical: true)
            case let .cards(list):
                ForEach(list) { card in
                    DiagnosticsCard(state: card, inspectLabel: words.inspectInput, inspect: inspect)
                }
            }
        }
    }
}
