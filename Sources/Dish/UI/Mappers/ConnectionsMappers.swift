// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishEngine
import Foundation
import SwiftUI

/// What the Connections page is drawn from: unified Satellite + Moonlight rows,
/// discovered hosts, bound controllers, discovery facts, and any active inline pairing.
struct ConnectionsInputs {
    let connections: [ConnectionSummary]
    let slots: [ControllerSlot]
    let facts: ConnectionsFacts
    let openPairing: OpenPairing?
    var discoveredConnections: [ConnectionSummary] = []
    var moonlightPin: MoonlightPinPrompt?
    var searchQuery = ""
}

struct ConnectionsScanAction: Equatable {
    let title: String
    let enabled: Bool
    let help: String

    init(title: String, enabled: Bool, help: String = L10n.app.scanAgainHelp) {
        self.title = title
        self.enabled = enabled
        self.help = help
    }
}

enum ConnectionsBlocker: Equatable {
    case priming(title: String, message: String, action: String, tone: Color)
    case denied(title: String, message: String, settings: SettingsLinkState, tone: Color)

    var tone: Color {
        switch self {
        case let .priming(_, _, _, tone), let .denied(_, _, _, tone): tone
        }
    }
}

struct ConnectionsZeroCanvasState: Equatable {
    let isScanning: Bool
    let title: String
    let message: String
    let getApp: String
    let getAppURL: URL?
}

struct ConnectionsEmptyFoundLineState: Equatable {
    let text: String
    let getApp: String
    let getAppURL: URL?
}

struct ConnectionsPairedSectionState: Equatable {
    let title: String
    let cards: [HomePcCardModel]
    let openPairing: OpenPairing?
    let moonlightPin: ActiveMoonlightPinState?
}

struct ConnectionsFoundSectionState: Equatable {
    let title: String
    let isSearching: Bool
    let searchingLabel: String
    let cards: [HomePcCardModel]
    let emptyLine: ConnectionsEmptyFoundLineState?
    let openPairing: OpenPairing?
    let moonlightPin: ActiveMoonlightPinState?
}

struct ConnectionsPageState: Equatable {
    let customConnectionTitle: String
    let customConnectionHelp: String
    let scan: ConnectionsScanAction
    let searchPrompt: String
    let pairedTitle: String
    let foundTitle: String
    let paired: ConnectionsPairedSectionState?
    let found: ConnectionsFoundSectionState?
    let blocker: ConnectionsBlocker?
    let zeroCanvas: ConnectionsZeroCanvasState?
    let searchEmpty: EmptyStateModel?
    let orphanMoonlightPin: ActiveMoonlightPinState?
    let forget: ForgetDialogState

    func card(withId id: String) -> HomePcCardModel? {
        if let card = paired?.cards.first(where: { $0.id == id }) {
            return card
        }
        return found?.cards.first { $0.id == id }
    }
}

func connectionsPageState(_ inputs: ConnectionsInputs, words: L10n = .app) -> ConnectionsPageState {
    PerfSignposts.withInterval("Mapper.ConnectionsPage") {
        buildConnectionsPageState(inputs, words: words)
    }
}

private func buildConnectionsPageState(_ inputs: ConnectionsInputs, words: L10n) -> ConnectionsPageState {
    let facts = inputs.facts
    let discoveredSummaries = unifiedDiscoveredSummaries(inputs)
    let query = inputs.searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
    let isFiltering = !query.isEmpty
    let slotsById = Dictionary(inputs.slots.map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })
    let paired = mappedPcCards(inputs.connections, query: query, slotsById: slotsById, facts: facts, words: words)
    let found = mappedPcCards(discoveredSummaries, query: query, slotsById: slotsById, facts: facts, words: words)
    let anyScanning = facts.scanning || facts.moonlight.scanning
    let permitted = facts.localNetworkPrimed && !facts.localNetworkDenied
    let blocker = connectionsBlocker(facts, hasFound: !discoveredSummaries.isEmpty, words: words)
    let pin = activeMoonlightPin(inputs.moonlightPin, words: words)
    let pairedIds = Set(paired.map(\.id))
    let foundIds = Set(found.map(\.id))
    let foundOptions = FoundSectionOptions(
        hasPaired: !paired.isEmpty,
        blocker: blocker,
        isSearching: permitted && anyScanning,
        isFiltering: isFiltering,
        pairing: inputs.openPairing,
        pin: pin
    )
    let zeroCanvas = isFiltering ? nil : zeroStateCanvas(
        pairedEmpty: inputs.connections.isEmpty,
        foundEmpty: discoveredSummaries.isEmpty,
        blocker: blocker,
        isSearching: permitted && (anyScanning || facts.discoveryActive),
        words: words
    )
    return ConnectionsPageState(
        customConnectionTitle: words.customConnection,
        customConnectionHelp: words.customConnectionHelp,
        scan: connectionsScanAction(scanning: anyScanning, words: words),
        searchPrompt: words.searchPcsPrompt,
        pairedTitle: words.pairedTitle,
        foundTitle: words.foundOnNetwork,
        paired: pairedSection(paired, pairedIds: pairedIds, pairing: inputs.openPairing, pin: pin, words: words),
        found: foundSection(found, foundIds: foundIds, options: foundOptions, words: words),
        blocker: blocker,
        zeroCanvas: zeroCanvas,
        searchEmpty: connectionsSearchEmpty(isFiltering: isFiltering, paired: paired, found: found, words: words),
        orphanMoonlightPin: pin.flatMap { pairedIds.contains($0.hostId) || foundIds.contains($0.hostId) ? nil : $0 },
        forget: connectionsForget(inputs, words: words)
    )
}

private func connectionsScanAction(scanning: Bool, words: L10n) -> ConnectionsScanAction {
    ConnectionsScanAction(title: scanning ? words.scanning : words.scanAgain, enabled: !scanning, help: words.scanAgainHelp)
}

private func connectionsForget(_ inputs: ConnectionsInputs, words: L10n) -> ForgetDialogState {
    forgetDialog(
        inputs.facts.pendingForget,
        connections: inputs.connections,
        slots: inputs.slots,
        remembered: inputs.facts.rememberedPads,
        words: words
    )
}

private func connectionsSearchEmpty(
    isFiltering: Bool,
    paired: [HomePcCardModel],
    found: [HomePcCardModel],
    words: L10n
) -> EmptyStateModel? {
    guard isFiltering, paired.isEmpty, found.isEmpty else { return nil }
    return EmptyStateModel(title: words.noMatchingPcsTitle, message: words.noMatchingPcsMessage)
}

func filterPcCards(_ cards: [HomePcCardModel], query: String) -> [HomePcCardModel] {
    let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return cards }
    return cards.filter { card in
        card.name.localizedCaseInsensitiveContains(trimmed)
            || card.visual.address.localizedCaseInsensitiveContains(trimmed)
            || card.visual.kindLabel.localizedCaseInsensitiveContains(trimmed)
            || card.visual.statusText.localizedCaseInsensitiveContains(trimmed)
    }
}

private func mappedPcCards(
    _ summaries: [ConnectionSummary],
    query: String,
    slotsById: [String: String],
    facts: ConnectionsFacts,
    words: L10n
) -> [HomePcCardModel] {
    let matched = query.isEmpty ? summaries : filterSummaries(summaries, query: query, facts: facts, words: words)
    return connectionsPcCards(matched, slotsById: slotsById, facts: facts, words: words)
}

private func filterSummaries(
    _ summaries: [ConnectionSummary],
    query: String,
    facts: ConnectionsFacts,
    words: L10n
) -> [ConnectionSummary] {
    summaries.filter { summary in
        let kindLabel = summary.kind == .moonlight ? words.moonlightHost : words.satellite
        if connectionTitle(summary).localizedCaseInsensitiveContains(query)
            || summary.address.localizedCaseInsensitiveContains(query)
            || kindLabel.localizedCaseInsensitiveContains(query)
        {
            return true
        }
        let pairing = facts.pairingInFlight.contains(summary.id)
            || facts.moonlight.pairingInFlight.contains(summary.id)
        return pcCardStatusText(summary, pairingInFlight: pairing, words: words)
            .localizedCaseInsensitiveContains(query)
    }
}

private func connectionsPcCards(
    _ summaries: [ConnectionSummary],
    slotsById: [String: String],
    facts: ConnectionsFacts,
    words: L10n
) -> [HomePcCardModel] {
    summaries.map { summary in
        let pairing = facts.pairingInFlight.contains(summary.id)
            || facts.moonlight.pairingInFlight.contains(summary.id)
        return homePcCardModel(summary, slotsById: slotsById, pairingInFlight: pairing, words: words)
    }
}

private func unifiedDiscoveredSummaries(_ inputs: ConnectionsInputs) -> [ConnectionSummary] {
    let knownIds = Set(inputs.connections.map(\.id))
    if !inputs.discoveredConnections.isEmpty {
        return inputs.discoveredConnections.filter { !knownIds.contains($0.id) }
    }
    let sat = foundServers(inputs.facts.discovered, known: inputs.connections).map {
        ConnectionSummary(
            id: $0.id,
            name: serverTitle($0),
            address: $0.ip,
            udpPort: $0.udpPort,
            live: .found,
            boundSlotId: nil,
            boundSlotIds: []
        )
    }
    let moon = inputs.facts.moonlight.discovered
        .filter { !knownIds.contains($0.id) }
        .map {
            ConnectionSummary(
                id: $0.id,
                name: moonlightHostTitle($0),
                address: $0.address,
                live: .found,
                boundSlotId: nil,
                kind: .moonlight,
                boundSlotIds: []
            )
        }
    return (sat + moon).sorted { $0.recordName < $1.recordName }
}

private func connectionsBlocker(_ facts: ConnectionsFacts, hasFound: Bool, words: L10n) -> ConnectionsBlocker? {
    guard !hasFound else { return nil }
    if !facts.localNetworkPrimed {
        return .priming(
            title: words.macosWillAskForTheNetwork,
            message: words.allowLocalNetworkToScan,
            action: words.continueAction,
            tone: DishTheme.primary
        )
    }
    if facts.localNetworkDenied {
        return .denied(
            title: words.localNetworkAccessIsOff,
            message: words.localNetworkDenied,
            settings: SettingsLinkState(
                title: words.openSystemSettings,
                url: URL(string: DishLinks.localNetworkSettings)
            ),
            tone: DishTheme.warning
        )
    }
    return nil
}

private func zeroStateCanvas(
    pairedEmpty: Bool,
    foundEmpty: Bool,
    blocker: ConnectionsBlocker?,
    isSearching: Bool,
    words: L10n
) -> ConnectionsZeroCanvasState? {
    guard pairedEmpty, foundEmpty, blocker == nil else { return nil }
    return ConnectionsZeroCanvasState(
        isScanning: isSearching,
        title: isSearching ? words.lookingForPcsOnYourNetwork : words.noPcsFoundYet,
        message: isSearching ? words.scanningOverMdnsAndBroadcast : words.aPcShowsUpHere,
        getApp: words.getSatellite,
        getAppURL: URL(string: DishLinks.satellite)
    )
}

private func pairedSection(
    _ cards: [HomePcCardModel],
    pairedIds: Set<String>,
    pairing: OpenPairing?,
    pin: ActiveMoonlightPinState?,
    words: L10n
) -> ConnectionsPairedSectionState? {
    guard !cards.isEmpty else { return nil }
    return ConnectionsPairedSectionState(
        title: words.pairedTitle,
        cards: cards,
        openPairing: pairing.flatMap { pairedIds.contains($0.server.id) ? $0 : nil },
        moonlightPin: pin.flatMap { pairedIds.contains($0.hostId) ? $0 : nil }
    )
}

private struct FoundSectionOptions {
    let hasPaired: Bool
    let blocker: ConnectionsBlocker?
    let isSearching: Bool
    let isFiltering: Bool
    let pairing: OpenPairing?
    let pin: ActiveMoonlightPinState?
}

private func foundSection(
    _ cards: [HomePcCardModel],
    foundIds: Set<String>,
    options: FoundSectionOptions,
    words: L10n
) -> ConnectionsFoundSectionState? {
    if options.isFiltering {
        guard !cards.isEmpty else { return nil }
    } else {
        guard options.blocker == nil, !cards.isEmpty || options.hasPaired else { return nil }
    }
    let emptyLine = !options.isFiltering && cards.isEmpty && !options.isSearching
        ? ConnectionsEmptyFoundLineState(
            text: words.noNewPcsFound,
            getApp: words.getSatellite,
            getAppURL: URL(string: DishLinks.satellite)
        )
        : nil
    return ConnectionsFoundSectionState(
        title: words.foundOnNetwork,
        isSearching: options.isSearching && !options.isFiltering,
        searchingLabel: words.searchingEllipsis,
        cards: cards,
        emptyLine: emptyLine,
        openPairing: options.pairing.flatMap { foundIds.contains($0.server.id) ? $0 : nil },
        moonlightPin: options.pin.flatMap { foundIds.contains($0.hostId) ? $0 : nil }
    )
}

private func activeMoonlightPin(_ prompt: MoonlightPinPrompt?, words: L10n) -> ActiveMoonlightPinState? {
    guard let prompt, let card = pinCard(on: prompt.host.id, prompt, words: words) else { return nil }
    return ActiveMoonlightPinState(hostId: prompt.host.id, card: card)
}
