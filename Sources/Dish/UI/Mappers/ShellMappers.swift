// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishEngine
import SwiftUI

/// The picture a rail item draws. No two destinations share a silhouette,
/// so the icon strip stays navigable.
enum RailGlyph: Equatable {
    case dish
    case pad
    case satellite
    case gear
}

/// One rail item as drawn.
struct RailItemState: Equatable, Identifiable {
    let destination: Destination
    let label: String
    let collapsedHelp: String
    let glyph: RailGlyph
    let active: Bool
    /// The dot on the glyph, nil when there is nothing to call out.
    let badge: Color?

    var id: Destination {
        destination
    }
}

/// One live PC row inside the multi-PC session popover (D-69 S6–S8).
struct LiveSessionRowState: Equatable, Identifiable {
    let id: String
    let name: String
    var detail: String
    let tone: Color
    let openLabel: String
    let reconnectLabel: String?
    let disconnectLabel: String?
    var showsLatency = false
}

/// The pill the shell shows on every page while at least one session is live (D-69 S0–S9).
struct StreamingPillState: Equatable {
    var text: String
    let help: String
    let dotColor: Color
    let hasTrouble: Bool
    let keepAwakeNote: String
    let configure: String
    let configureHelp: String
    let reconnectGroupLabel: String?
    var rows: [LiveSessionRowState]
    var singleSessionId: String?
}

/// The app-wide microphone chip.
struct MicChipState: Equatable {
    let text: String
    let live: Bool
    let help: String
}

/// The line under the page title.
enum ShellSubline: Equatable {
    /// The dashboard headline and summary, under the dot that colours them.
    case status(headline: String, summary: String, accent: Color)
    /// A page's own line.
    case note(String)
}

/// Shell-owned Satellite pairing overlay state (nil while inside Setup or minimized).
struct ShellPairingOverlayState: Equatable {
    let title: String
    let closeHelp: String
    let openPairing: OpenPairing
}

/// Shell-owned Moonlight PIN overlay state (nil while inside Setup or minimized).
struct ShellMoonlightPinOverlayState: Equatable {
    let title: String
    let closeHelp: String
    let pin: ActiveMoonlightPinState
}

/// Everything the shell draws around a page.
struct ShellState: Equatable {
    let top: [RailItemState]
    /// The Set up action's label, between the destinations and the footer.
    let setUp: String
    let setUpCollapsedHelp: String
    let footer: [RailItemState]
    let version: String
    let railCollapsed: Bool
    let title: String
    let subtitle: String
    let showsBack: Bool
    let pill: StreamingPillState?
    let mic: MicChipState?
    let subline: ShellSubline
    let customConnection: CustomConnectionSheetState
    let pairingOverlay: ShellPairingOverlayState?
    let moonlightPinOverlay: ShellMoonlightPinOverlayState?
    let multiStreamJoinPrompt: MultiStreamJoinPrompt?
    let validSlotIds: [String]
    let validConnectionIds: [String]
}

/// What the shell reads beyond the navigation state (narrow slice — V14).
struct ShellInputs {
    let chrome: ShellChromeFacts
    let connections: [ConnectionSummary]
    let slots: [ControllerSlot]
    let mic: MicIndicatorState
    let customConnection: CustomConnectionSheetState
    let openPairing: OpenPairing?
    let pairingOverlayVisible: Bool
    let moonlightPin: MoonlightPinPrompt?
    let moonlightPinOverlayVisible: Bool
    let multiStreamJoinPrompt: MultiStreamJoinPrompt?

    init(
        chrome: ShellChromeFacts = ShellChromeFacts(),
        connections: [ConnectionSummary] = [],
        slots: [ControllerSlot] = [],
        mic: MicIndicatorState = .hidden,
        customConnection: CustomConnectionSheetState = CustomConnectionSheetState(),
        openPairing: OpenPairing? = nil,
        pairingOverlayVisible: Bool = true,
        moonlightPin: MoonlightPinPrompt? = nil,
        moonlightPinOverlayVisible: Bool = true,
        multiStreamJoinPrompt: MultiStreamJoinPrompt? = nil
    ) {
        self.chrome = chrome
        self.connections = connections
        self.slots = slots
        self.mic = mic
        self.customConnection = customConnection
        self.openPairing = openPairing
        self.pairingOverlayVisible = pairingOverlayVisible
        self.moonlightPin = moonlightPin
        self.moonlightPinOverlayVisible = moonlightPinOverlayVisible
        self.multiStreamJoinPrompt = multiStreamJoinPrompt
    }
}

func shellState(_ navigation: NavigationState, _ inputs: ShellInputs, words: L10n = .app) -> ShellState {
    let badge = updateBadge(inputs.chrome.update)
    let top: [Destination] = [.home, .controllers, .connections]
    let footer: [Destination] = [.settings]
    let subline = shellSubline(navigation, connections: inputs.connections, words: words)
    let pill = streamingPill(wake: inputs.chrome.wake, connections: inputs.connections, slots: inputs.slots, words: words)
    let inSetup = isSetupPage(navigation.path.last)
    return ShellState(
        top: top.map { railItem($0, navigation: navigation, badge: nil, words: words) },
        setUp: words.setUp,
        setUpCollapsedHelp: words.shortcutTooltip(words.setUp, "⌘N"),
        footer: footer.map { railItem($0, navigation: navigation, badge: badge, words: words) },
        version: words.railVersion(inputs.chrome.update.currentVersion),
        railCollapsed: navigation.railCollapsed,
        title: pageTitle(navigation, words: words),
        subtitle: shellSubtitle(from: subline),
        showsBack: !navigation.path.isEmpty,
        pill: pill,
        mic: shellMicChip(inputs.mic, words: words),
        subline: subline,
        customConnection: inputs.customConnection,
        pairingOverlay: shellPairingOverlay(inSetup: inSetup, inputs: inputs, words: words),
        moonlightPinOverlay: shellMoonlightPinOverlay(inSetup: inSetup, inputs: inputs, words: words),
        multiStreamJoinPrompt: inputs.multiStreamJoinPrompt,
        validSlotIds: inputs.slots.map(\.id),
        validConnectionIds: inputs.connections.flatMap { [$0.id] + $0.alternateIds }
    )
}

private func isSetupPage(_ page: Page?) -> Bool {
    if case .setup = page {
        return true
    }
    return false
}

private func shellPairingOverlay(inSetup: Bool, inputs: ShellInputs, words: L10n) -> ShellPairingOverlayState? {
    guard !inSetup, inputs.pairingOverlayVisible, let open = inputs.openPairing else { return nil }
    return ShellPairingOverlayState(
        title: words.pairWith(serverTitle(open.server)),
        closeHelp: words.close,
        openPairing: open
    )
}

private func shellMoonlightPinOverlay(inSetup: Bool, inputs: ShellInputs, words: L10n) -> ShellMoonlightPinOverlayState? {
    guard !inSetup,
          inputs.moonlightPinOverlayVisible,
          let prompt = inputs.moonlightPin,
          let card = pinCard(on: prompt.host.id, prompt, words: words) else
    {
        return nil
    }
    return ShellMoonlightPinOverlayState(
        title: words.pairWith(moonlightHostTitle(prompt.host)),
        closeHelp: words.close,
        pin: ActiveMoonlightPinState(hostId: prompt.host.id, card: card)
    )
}

func shellSubtitle(from subline: ShellSubline) -> String {
    switch subline {
    case let .status(headline, summary, _):
        summary.isEmpty ? headline : "\(headline) · \(summary)"
    case let .note(text):
        text
    }
}

/// Restores a previously remembered root destination (clamped to root places)
/// only at startup when no welcome screen or pushed page is already active.
func restoredRootDestination(storedRawValue: String, state: NavigationState) -> Destination? {
    guard !state.showingWelcome,
          state.path.isEmpty,
          let destination = Destination(rawValue: storedRawValue),
          destination != state.destination else
    {
        return nil
    }
    return destination
}

private func railItem(_ destination: Destination, navigation: NavigationState, badge: Color?, words: L10n) -> RailItemState {
    let title = destinationTitle(destination, words: words)
    return RailItemState(
        destination: destination,
        label: title,
        collapsedHelp: words.shortcutTooltip(title, railShortcut(destination)),
        glyph: railGlyph(destination),
        active: navigation.destination == destination,
        badge: badge
    )
}

private func railShortcut(_ destination: Destination) -> String {
    switch destination {
    case .home: "⌘1"
    case .controllers: "⌘2"
    case .connections: "⌘3"
    case .settings: "⌘4"
    }
}

func railGlyph(_ destination: Destination) -> RailGlyph {
    switch destination {
    case .home: .dish
    case .controllers: .pad
    case .connections: .satellite
    case .settings: .gear
    }
}

func destinationTitle(_ destination: Destination, words: L10n = .app) -> String {
    switch destination {
    case .home: words.home
    case .controllers: words.controllers
    case .connections: words.connections
    case .settings: words.settings
    }
}

func pushedPageTitle(_ page: Page, words: L10n = .app) -> String {
    switch page {
    case .diagnostics: words.diagnostics
    case .inspector: words.inspectorTitle
    case .crashReport: words.crashReport
    case .licenses: words.openSourceLicenses
    case .controller: words.controllerDetails
    case .editBinding: words.editBinding
    case .pcDetail: words.pcDetails
    case .appLibrary: words.libraryTitle
    case .deadZones: words.deadZonesAndMotion
    case .setup: words.setUpDish
    case .help: words.helpAndFaq
    case .checkButtons: words.checkTheButtons
    case .helpSupport: words.helpSupportThisController
    case .supportReport: words.contactSupport
    case .support: words.supportDish
    }
}

/// The top page's title: the pushed page's, or the destination's at the root.
func pageTitle(_ navigation: NavigationState, words: L10n = .app) -> String {
    guard let page = navigation.path.last else { return destinationTitle(navigation.destination, words: words) }
    return pushedPageTitle(page, words: words)
}

/// A dot on Settings while a newer release waits; warning tone when required.
func updateBadge(_ update: UpdateStatus) -> Color? {
    switch update.phase {
    case .available: update.required ? DishTheme.warning : DishTheme.primary
    case .disabled, .idle, .checking, .upToDate, .failed: nil
    }
}

/// S0–S9 live session pill & popover (D-69).
func streamingPill(
    wake: WakeState,
    connections: [ConnectionSummary],
    slots: [ControllerSlot] = [],
    words: L10n = .app
) -> StreamingPillState? {
    let active = activeSessions(connections: connections, slots: slots).filter(showsInStreamingPill)
    guard !active.isEmpty || wake.streamingSlotCount > 0 else { return nil }
    let sorted = active.sorted(by: worstSessionFirst)
    let trouble = sorted.filter { $0.live == .unstable || $0.live == .connecting }
    let hasUnstable = sorted.contains { $0.live == .unstable }
    let hasLost = sorted.contains { $0.live == .connecting }
    let totalPads = max(wake.streamingSlotCount, sorted.reduce(0) { $0 + $1.boundSlotIds.count })
    let headline = pillHeadline(
        active: sorted,
        totalPads: totalPads,
        hasUnstable: hasUnstable,
        hasLost: hasLost,
        wake: wake,
        words: words
    )
    let rows = sorted.map { sessionPopoverRow($0, words: words) }
    let groupReconnect = trouble.isEmpty ? nil : words.reconnectNPcs(trouble.count)
    return StreamingPillState(
        text: headline,
        help: words.liveSessionsTooltip,
        dotColor: trouble.isEmpty ? DishTheme.success : DishTheme.warning,
        hasTrouble: !trouble.isEmpty,
        keepAwakeNote: keepAwakeSummary(wake.reach, words: words),
        configure: words.configure,
        configureHelp: words.configureKeepAwake,
        reconnectGroupLabel: groupReconnect,
        rows: rows,
        singleSessionId: active.count == 1 ? active.first?.id : nil
    )
}

private func showsInStreamingPill(_ session: ConnectionSummary) -> Bool {
    guard session.kind == .satellite, session.live == .connected else { return true }
    return !session.boundSlotIds.isEmpty
}

/// Enriches a structural `StreamingPillState` with 1 Hz latency telemetry inside
/// the isolated `LiveStreamingPillLeaf` so `ShellView` never re-evaluates on RTT ticks.
func streamingPillWithTelemetry(
    _ state: StreamingPillState,
    telemetry: [String: HostLiveTelemetry],
    words: L10n = .app
) -> StreamingPillState {
    var enriched = state
    if let singleId = state.singleSessionId, let ms = telemetry[singleId]?.latencyMs {
        enriched.text = "\(state.text) · \(words.latencyMs(Int(ms.rounded())))"
    }
    enriched.rows = state.rows.map { row in
        guard row.showsLatency, let ms = telemetry[row.id]?.latencyMs else { return row }
        var updated = row
        updated.detail = "\(row.detail) · \(words.latencyMs(Int(ms.rounded())))"
        return updated
    }
    return enriched
}

func activeSessions(connections: [ConnectionSummary], slots: [ControllerSlot]) -> [ConnectionSummary] {
    let boundIds = Set(slots.compactMap(\.boundConnectionId))
    return connections.filter { conn in
        switch conn.live {
        case .connected, .unstable: true
        case .connecting: boundIds.contains(conn.id) || !conn.boundSlotIds.isEmpty
        case .found, .stale, .saved, .ready: false
        }
    }
}

func worstSessionFirst(_ lhs: ConnectionSummary, _ rhs: ConnectionSummary) -> Bool {
    let rank: (LinkState) -> Int = { state in
        switch state {
        case .connecting: 0
        case .unstable: 1
        case .connected: 2
        default: 3
        }
    }
    let lr = rank(lhs.live)
    let rr = rank(rhs.live)
    return lr != rr ? lr < rr : connectionTitle(lhs).localizedStandardCompare(connectionTitle(rhs)) == .orderedAscending
}

private func pillHeadline(
    active: [ConnectionSummary],
    totalPads: Int,
    hasUnstable: Bool,
    hasLost: Bool,
    wake: WakeState,
    words: L10n
) -> String {
    guard !active.isEmpty else { return keepAwakeSummary(wake.reach, words: words) }
    if active.count == 1, let single = active.first {
        return singleSessionPillText(single, padCount: max(single.boundSlotIds.count, totalPads), words: words)
    }
    if hasUnstable, hasLost {
        return words.nPcsConnectionIssues(active.count)
    }
    if hasUnstable {
        return words.nPcsStoppedResponding(active.count)
    }
    if hasLost {
        return words.nPcsConnectionIssues(active.count)
    }
    return words.nPcsStreamingNPads(active.count, totalPads)
}

private func singleSessionPillText(_ conn: ConnectionSummary, padCount: Int, words: L10n) -> String {
    let status: String = switch conn.live {
    case .unstable: words.stoppedResponding
    case .connecting: words.connectionLost
    default: words.streaming
    }
    var parts = [connectionTitle(conn), status]
    if padCount > 0 {
        parts.append(words.nPads(padCount))
    }
    return parts.joined(separator: " · ")
}

private func sessionPopoverRow(_ conn: ConnectionSummary, words: L10n) -> LiveSessionRowState {
    let trouble = conn.live == .unstable || conn.live == .connecting
    let tone = trouble ? DishTheme.warning : DishTheme.success
    let status: String = switch conn.live {
    case .unstable: words.stoppedResponding
    case .connecting: words.connectionLost
    default: words.streaming
    }
    var detailParts = [status]
    if !conn.boundSlotIds.isEmpty {
        detailParts.append(words.nPads(conn.boundSlotIds.count))
    }
    return LiveSessionRowState(
        id: conn.id,
        name: connectionTitle(conn),
        detail: detailParts.joined(separator: " · "),
        tone: tone,
        openLabel: words.openMenu,
        reconnectLabel: trouble ? words.reconnect : nil,
        disconnectLabel: words.disconnect,
        showsLatency: conn.live == .connected
    )
}

private func keepAwakeSummary(_ reach: KeepAwakeReach, words: L10n) -> String {
    switch reach {
    case .systemAndDisplay: words.streamingDisplayKeptAwake
    case .system: words.streamingComputerKeptAwake
    case .none: words.streaming
    }
}

func sessionStatusLabel(_ live: LinkState, words: L10n) -> String {
    switch live {
    case .unstable: words.stoppedResponding
    case .connecting: words.connectionLost
    default: words.streaming
    }
}

func shellMicChip(_ state: MicIndicatorState, words: L10n = .app) -> MicChipState? {
    switch state {
    case .hidden: nil
    case .live: MicChipState(text: words.micLive, live: true, help: words.micLiveClickToMute)
    case .muted: MicChipState(text: words.micMuted, live: false, help: words.micMutedClickToUnmute)
    }
}

/// The pages that carry their own line; every other page carries the
/// dashboard's.
func shellSubline(_ navigation: NavigationState, connections: [ConnectionSummary], words: L10n = .app) -> ShellSubline {
    let liveCount = liveConnections(connections).count
    let status = ShellSubline.status(
        headline: dashboardStatusText(connections, words: words),
        summary: dashboardSummaryText(connections, words: words),
        accent: dashboardAccent(liveCount: liveCount)
    )
    switch navigation.path.last {
    case .licenses: return .note(words.licensesSubtitle)
    case .setup: return .note(words.nothingIsChangedUntilTheLastStep)
    case .help: return .note(words.helpSubline)
    case .support: return .note(words.donationsKeepItFree)
    case .diagnostics, .inspector, .crashReport, .controller, .editBinding, .pcDetail, .appLibrary,
         .deadZones, .checkButtons, .helpSupport, .supportReport, nil:
        return status
    }
}
