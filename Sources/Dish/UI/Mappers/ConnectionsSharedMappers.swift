// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishEngine
import Foundation
import SwiftUI

// MARK: - A connection's words

/// A connection's display name: its advertised name, or its address when it
/// has none.
func connectionTitle(_ summary: ConnectionSummary) -> String {
    summary.name.isEmpty ? summary.address : summary.name
}

/// The address line, numeric and untranslated: a satellite's IP and UDP
/// port, a Moonlight host's address and the protocol's name.
func connectionAddressLine(_ summary: ConnectionSummary) -> String {
    switch summary.kind {
    case .satellite, .bluetooth: summary.udpPort.map { "\(summary.address) • UDP \($0)" } ?? summary.address
    case .moonlight: "\(summary.address) • Moonlight"
    }
}

/// The one-way latency while a session is up and has an ack to show for it.
func latencyText(_ summary: ConnectionSummary, latencyMs: Double? = nil, words: L10n = .app) -> String? {
    guard showsLatency(summary.live), let latencyMs else { return nil }
    return String(format: "%.1f ms", locale: words.catalog.locale, latencyMs)
}

// MARK: - Chips

/// A chip's word, its colour token, and the line its hover shows.
struct ChipState: Equatable {
    let text: String
    let color: Color
    var help = ""
}

func tierChip(_ kind: ConnectionKind, words: L10n = .app) -> ChipState {
    ChipState(text: linkTierText(kind, words: words), color: linkTierColor(kind), help: linkTierHelp(kind, words: words))
}

func linkChip(_ state: LinkState, words: L10n = .app) -> ChipState {
    ChipState(text: linkStateText(state, words: words), color: linkChipColor(state))
}

/// The desktops' tones: live in the success colour, every state that waits
/// on something in the warning colour, a reachable paired host in the accent.
func linkChipColor(_ state: LinkState) -> Color {
    switch state {
    case .connected: DishTheme.success
    case .connecting, .unstable, .stale: DishTheme.warning
    case .ready: DishTheme.primary
    case .found, .saved: DishTheme.muted
    }
}

/// Nothing for a satellite that is current or not negotiated with yet.
func compatChip(_ compat: ProtocolCompat, words: L10n = .app) -> ChipState? {
    protocolCompatText(compat, words: words).map { ChipState(text: $0, color: protocolCompatColor(compat)) }
}

// MARK: - Shared scan, priming, found rows, actions, and Forget

/// The section header's Scan button and the bar under it while discovery runs.
struct ScanControlState: Equatable {
    let title: String
    let enabled: Bool
    let showsBar: Bool
    var statusLabel: String?
}

func scanControl(
    scanning: Bool,
    discoveryActive: Bool = false,
    hasAnyPcs: Bool = false,
    denied: Bool = false,
    primed: Bool = true,
    idleTitle: String? = nil,
    words: L10n = .app
) -> ScanControlState {
    let label = idleTitle ?? words.scanAgain
    let activelySearching = primed && !denied && (scanning || discoveryActive)
    let showHeaderBar = activelySearching && hasAnyPcs
    return ScanControlState(
        title: scanning ? words.scanning : label,
        enabled: !scanning,
        showsBar: showHeaderBar,
        statusLabel: showHeaderBar ? words.searchingEllipsis : nil
    )
}

/// An empty list's card, with the refusal under it when macOS is the reason.
struct EmptyStateModel: Equatable {
    let title: String
    let message: String
    var hint: String?
}

/// Live empty-state loader card while foreground LAN discovery searches (D-83.3).
struct LookingForPcsState: Equatable {
    let title: String
    let message: String
    let getApp: String
    let getAppURL: URL?
    let customAction: String
    let scanAction: String
    let scanEnabled: Bool
}

/// An empty list after a scan: the card and its ways forward, plus Settings on refusal.
struct NothingFoundState: Equatable {
    let card: EmptyStateModel
    let getApp: String
    let getAppURL: URL?
    let secondary: String
    var customAction: String?
    var settings: SettingsLinkState?
}

/// A button that opens a pane of System Settings.
struct SettingsLinkState: Equatable {
    let title: String
    let url: URL?
}

/// Explain-then-ask card: why macOS is about to ask, and Continue + Custom connection (D-67, D-83).
struct PrimingCardState: Equatable {
    let title: String
    let message: String
    let action: String
    var customAction: String?
}

struct FoundRowState: Equatable, Identifiable {
    let id: String
    let title: String
    let detail: String
    let chips: [ChipState]
    let pairTitle: String
    let pairEnabled: Bool
    let pairing: OpenPairing?
}

struct SatelliteActionState: Equatable, Identifiable {
    let kind: SatelliteRowAction
    let title: String
    let enabled: Bool
    let working: Bool

    var id: String {
        title
    }
}

/// The row's ⋯ menu: its accessible name and the one destructive item.
struct RowMenuState: Equatable {
    let label: String
    let forget: String
}

/// Nil once the scan that raises the prompt has been explained and run.
func primingCard(_ facts: ConnectionsFacts, words: L10n = .app) -> PrimingCardState? {
    guard !facts.localNetworkPrimed else { return nil }
    return PrimingCardState(
        title: words.macosWillAskForTheNetwork,
        message: words.allowLocalNetworkToScan,
        action: words.continueAction,
        customAction: words.customConnection
    )
}

/// Privacy & Security › Local Network, offered only once macOS has refused.
func localNetworkSettings(denied: Bool, words: L10n = .app) -> SettingsLinkState? {
    guard denied else { return nil }
    return SettingsLinkState(title: words.openSystemSettings, url: URL(string: DishLinks.localNetworkSettings))
}

func foundRow(_ server: DiscoveredServer, _ inputs: ConnectionsInputs, words: L10n = .app) -> FoundRowState {
    let pairing = inputs.facts.pairingInFlight.contains(server.id)
    return FoundRowState(
        id: server.id,
        title: serverTitle(server),
        detail: foundServerDetail(server, words: words),
        chips: [tierChip(.satellite, words: words), linkChip(.found, words: words)],
        pairTitle: pairing ? words.pairing : words.pair,
        pairEnabled: !pairing,
        pairing: openCard(on: server.id, inputs.openPairing)
    )
}

private func openCard(on id: String, _ open: OpenPairing?) -> OpenPairing? {
    open?.server.id == id ? open : nil
}

/// Primary actions by Satellite link state (shared unit contract for `.connecting` -> enabled Cancel).
func satelliteActions(_ summary: ConnectionSummary, pairing: Bool, words: L10n = .app) -> [SatelliteActionState] {
    switch summary.live {
    case .connected, .unstable:
        [SatelliteActionState(kind: .disconnect, title: words.disconnect, enabled: true, working: false)]
    case .connecting:
        [SatelliteActionState(kind: .cancel, title: words.cancel, enabled: true, working: false)]
    case .stale:
        [SatelliteActionState(kind: .pair, title: pairing ? words.pairing : words.pair, enabled: !pairing, working: pairing)]
    case .found, .saved, .ready:
        [SatelliteActionState(kind: .connect, title: pairing ? words.pairing : words.connect, enabled: !pairing, working: pairing)]
    }
}

/// The confirmation a Forget raises; hidden while nothing waits on it.
struct ForgetDialogState: Equatable {
    let shown: Bool
    let title: String
    let message: String
    let confirm: String
    let cancel: String
}

/// It names every pad it drops, one per line, the ones bound now and the
/// ones remembered for a pad that is away: "some bindings will be lost" is
/// not a confirmation. A Moonlight host keeps its own record of this device,
/// and the words say so.
func forgetDialog(
    _ pendingId: String?,
    connections: [ConnectionSummary],
    slots: [ControllerSlot],
    remembered: [String: [String]] = [:],
    words: L10n = .app
) -> ForgetDialogState {
    let summary = connections.first { $0.id == pendingId }
    guard let summary else {
        return ForgetDialogState(shown: false, title: "", message: "", confirm: words.forget, cancel: words.cancel)
    }
    let name = connectionTitle(summary)
    let lead = summary.kind == .moonlight ? words.forgetMoonlightHelp(name) : words.pairingKeyIsDeleted
    let bound = summary.boundSlotIds.map { id in slots.first { $0.id == id }?.name ?? id }
    let pads = bound + (remembered[summary.id] ?? [])
    let dropped = pads.isEmpty ? [] : [words.bindingsRideOnIt(pads.count)] + pads.map { "· \($0)" }
    return ForgetDialogState(
        shown: true,
        title: words.forgetQuestion(name),
        message: ([lead] + dropped).joined(separator: "\n"),
        confirm: words.forget,
        cancel: words.cancel
    )
}
