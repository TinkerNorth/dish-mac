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
}

struct ConnectionsScanAction: Equatable {
    let title: String
    let enabled: Bool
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
    let scan: ConnectionsScanAction
    let pairedTitle: String
    let foundTitle: String
    let paired: ConnectionsPairedSectionState?
    let found: ConnectionsFoundSectionState?
    let blocker: ConnectionsBlocker?
    let zeroCanvas: ConnectionsZeroCanvasState?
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
    let facts = inputs.facts
    let discovered = unifiedDiscoveredSummaries(inputs)
    let pairedCards = connectionsPcCards(inputs.connections, inputs: inputs, words: words)
    let foundCards = connectionsPcCards(discovered, inputs: inputs, words: words)
    let anyScanning = facts.scanning || facts.moonlight.scanning
    let permitted = facts.localNetworkPrimed && !facts.localNetworkDenied
    let isSearching = permitted && (anyScanning || facts.discoveryActive)
    let blocker = connectionsBlocker(facts, hasFound: !foundCards.isEmpty, words: words)
    let pin = activeMoonlightPin(inputs.moonlightPin, words: words)
    let pairedIds = Set(pairedCards.map(\.id))
    let foundIds = Set(foundCards.map(\.id))

    return ConnectionsPageState(
        customConnectionTitle: words.customConnection,
        scan: ConnectionsScanAction(title: anyScanning ? words.scanning : words.scanAgain, enabled: !anyScanning),
        pairedTitle: words.pairedTitle,
        foundTitle: words.foundOnNetwork,
        paired: pairedSection(pairedCards, pairedIds: pairedIds, pairing: inputs.openPairing, pin: pin, words: words),
        found: foundSection(
            foundCards,
            foundIds: foundIds,
            hasPaired: !pairedCards.isEmpty,
            blocker: blocker,
            isSearching: isSearching,
            pairing: inputs.openPairing,
            pin: pin,
            words: words
        ),
        blocker: blocker,
        zeroCanvas: zeroStateCanvas(
            pairedEmpty: pairedCards.isEmpty,
            foundEmpty: foundCards.isEmpty,
            blocker: blocker,
            isSearching: isSearching,
            words: words
        ),
        orphanMoonlightPin: pin.flatMap { pairedIds.contains($0.hostId) || foundIds.contains($0.hostId) ? nil : $0 },
        forget: forgetDialog(
            facts.pendingForget,
            connections: inputs.connections,
            slots: inputs.slots,
            remembered: facts.rememberedPads,
            words: words
        )
    )
}

private func connectionsPcCards(
    _ summaries: [ConnectionSummary],
    inputs: ConnectionsInputs,
    words: L10n
) -> [HomePcCardModel] {
    summaries.map { summary in
        let pairing = inputs.facts.pairingInFlight.contains(summary.id)
            || inputs.facts.moonlight.pairingInFlight.contains(summary.id)
        return homePcCardModel(summary, slots: inputs.slots, pairingInFlight: pairing, words: words)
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

private func foundSection(
    _ cards: [HomePcCardModel],
    foundIds: Set<String>,
    hasPaired: Bool,
    blocker: ConnectionsBlocker?,
    isSearching: Bool,
    pairing: OpenPairing?,
    pin: ActiveMoonlightPinState?,
    words: L10n
) -> ConnectionsFoundSectionState? {
    guard blocker == nil, !cards.isEmpty || hasPaired else { return nil }
    let emptyLine = cards.isEmpty && !isSearching
        ? ConnectionsEmptyFoundLineState(
            text: words.noNewPcsFound,
            getApp: words.getSatellite,
            getAppURL: URL(string: DishLinks.satellite)
        )
        : nil
    return ConnectionsFoundSectionState(
        title: words.foundOnNetwork,
        isSearching: isSearching,
        searchingLabel: words.searchingEllipsis,
        cards: cards,
        emptyLine: emptyLine,
        openPairing: pairing.flatMap { foundIds.contains($0.server.id) ? $0 : nil },
        moonlightPin: pin.flatMap { foundIds.contains($0.hostId) ? $0 : nil }
    )
}

private func activeMoonlightPin(_ prompt: MoonlightPinPrompt?, words: L10n) -> ActiveMoonlightPinState? {
    guard let prompt, let card = pinCard(on: prompt.host.id, prompt, words: words) else { return nil }
    return ActiveMoonlightPinState(hostId: prompt.host.id, card: card)
}
