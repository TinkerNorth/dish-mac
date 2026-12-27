// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishEngine
import Foundation
import SwiftUI

/// Narrow inputs for `PcDetailPage` (V14: never reads `ShellFacts`).
struct PcDetailInputs {
    let connectionId: String
    let connections: [ConnectionSummary]
    let slots: [ControllerSlot]
    let connectionsFacts: ConnectionsFacts
    let screenSnapshots: [String: PcScreenSnapshot]
    let rememberedScreenGrants: [String: RememberedScreenGrant]
    let playWindowOpenConnectionId: String?
    let heldScreenViewerTagHex: String?
    let openPairing: OpenPairing?
    let wakingConnectionIds: Set<String>
    let wakeFailedConnectionIds: Set<String>
    let globalStreamSettings: StreamQuickSettings
    let pcStreamOverride: StreamSettingsOverride
    let hostCapabilities: StreamHostCapabilityGate
    let displayMetrics: ScreenDisplayMetrics
    let clipboardSyncEnabled: Bool
    let swapCommandControl: Bool

    init(
        connectionId: String,
        connections: [ConnectionSummary],
        slots: [ControllerSlot],
        connectionsFacts: ConnectionsFacts,
        screenSnapshots: [String: PcScreenSnapshot] = [:],
        rememberedScreenGrants: [String: RememberedScreenGrant] = [:],
        playWindowOpenConnectionId: String? = nil,
        heldScreenViewerTagHex: String? = nil,
        openPairing: OpenPairing? = nil,
        wakingConnectionIds: Set<String> = [],
        wakeFailedConnectionIds: Set<String> = [],
        globalStreamSettings: StreamQuickSettings = StreamQuickSettings(),
        pcStreamOverride: StreamSettingsOverride = StreamSettingsOverride(),
        hostCapabilities: StreamHostCapabilityGate = .unrestricted,
        displayMetrics: ScreenDisplayMetrics = ScreenDisplayMetrics(),
        clipboardSyncEnabled: Bool = false,
        swapCommandControl: Bool = false
    ) {
        self.connectionId = connectionId
        self.connections = connections
        self.slots = slots
        self.connectionsFacts = connectionsFacts
        self.screenSnapshots = screenSnapshots
        self.rememberedScreenGrants = rememberedScreenGrants
        self.playWindowOpenConnectionId = playWindowOpenConnectionId
        self.heldScreenViewerTagHex = heldScreenViewerTagHex
        self.openPairing = openPairing
        self.wakingConnectionIds = wakingConnectionIds
        self.wakeFailedConnectionIds = wakeFailedConnectionIds
        self.globalStreamSettings = globalStreamSettings
        self.pcStreamOverride = pcStreamOverride
        self.hostCapabilities = hostCapabilities
        self.displayMetrics = displayMetrics
        self.clipboardSyncEnabled = clipboardSyncEnabled
        self.swapCommandControl = swapCommandControl
    }
}

/// Active pairing banner shown inside `PcDetailPage` so the 4-digit pairing code
/// remains visible if the user navigates to or inspects that PC mid-pairing.
struct PcDetailActivePairingState: Equatable {
    let title: String
    let prompt: String
    let clientPinCells: [String]
    let statusText: String
    let statusTone: Color
    let showPairingLabel: String
    let cancelLabel: String
    let serverId: String
}

struct PcDetailBoundPad: Equatable, Identifiable {
    let id: String
    let name: String
    let slotText: String
    let emulatedAs: String
}

struct PcDetailBindablePad: Equatable, Identifiable {
    let id: String
    let name: String
}

struct PcDetailTelemetryRow: Equatable, Identifiable {
    let id: String
    let label: String
    let value: String
}

struct PcDetailCapabilities: Equatable {
    let protocolText: String
    let backendLabel: String?
    let backendValue: String?
    let backendTone: Color?
    let mouseControlLabel: String
    let mouseControlValue: String
    let mouseControlTone: Color
    let hapticAudioLabel: String
    let hapticAudioValue: String
    let hapticAudioTone: Color
}

struct PcDetailLoadedState: Equatable {
    let id: String
    let name: String
    let kindLabel: String
    let address: String
    let udpPortText: String
    let hasAddress: Bool
    let canEditAddress: Bool
    var editAddressLabel = ""
    let copyableText: String
    let isMoonlight: Bool
    let live: LinkState
    let isLive: Bool
    let statusText: String
    let statusTone: Color
    var fingerprintLabel = ""
    let fingerprintValue: String
    let activePairing: PcDetailActivePairingState?
    let capabilities: PcDetailCapabilities
    let screen: PcDetailScreenState?
    let yoursSlots: Int
    let elsewhereSlots: Int
    let maxSlots: Int
    let slotsSummary: String
    let slotsAccessibility: String
    let boundPads: [PcDetailBoundPad]
    let bindablePads: [PcDetailBindablePad]
    let canBindController: Bool
    var bindControllerLabel = ""
    var emptyPadsNote = ""
    let appPicker: AppPickerState?
    let primaryAction: PcCardCommandSpec.PrimaryAction?
    let primaryLabel: String?
    let primaryProminent: Bool
    let canDisconnect: Bool
    var disconnectLabel = ""
    let disconnectNote: String?
    let isPaired: Bool
    var forgetLabel = ""
    let forgetConfirm: ForgetPcConfirmation
    let commandSpec: PcCardCommandSpec
    let streamQuality: StreamSettingsOverrideVisual?
    let advanced: PcDetailAdvancedState?
}

enum PcDetailPageState: Equatable {
    case missing(title: String, message: String)
    case loaded(PcDetailLoadedState)
}

func pcDetailPageState(_ inputs: PcDetailInputs, words: L10n = .app) -> PcDetailPageState {
    guard let summary = inputs.connections.first(where: { $0.id == inputs.connectionId }) else {
        return .missing(title: words.noPcsYet, message: words.installSatelliteOrAddMoonlight)
    }
    let pairingInFlight = inputs.connectionsFacts.pairingInFlight.contains(summary.id)
        || inputs.connectionsFacts.moonlight.pairingInFlight.contains(summary.id)
    let card = homePcCardModel(
        summary,
        slots: inputs.slots,
        pairingInFlight: pairingInFlight,
        isWaking: inputs.wakingConnectionIds.contains(summary.id),
        wakeFailed: inputs.wakeFailedConnectionIds.contains(summary.id),
        words: words
    )
    return .loaded(buildPcDetailLoadedState(summary: summary, card: card, inputs: inputs, words: words))
}

private func buildPcDetailLoadedState(
    summary: ConnectionSummary,
    card: HomePcCardModel,
    inputs: PcDetailInputs,
    words: L10n
) -> PcDetailLoadedState {
    let capacity = max(1, summary.maxControllers)
    let total = min(capacity, summary.boundSlotIds.count + max(0, summary.otherSlots))
    let snap = inputs.screenSnapshots[summary.id]
    let showDetail = summary.live != .found
    var state = PcDetailLoadedState(
        id: summary.id,
        name: card.name,
        kindLabel: card.visual.kindLabel,
        address: summary.address,
        udpPortText: pcDetailUdpPortText(summary),
        hasAddress: !summary.address.isEmpty,
        canEditAddress: summary.kind != .bluetooth && showDetail,
        copyableText: summary.address.isEmpty ? card.name : summary.address,
        isMoonlight: summary.kind == .moonlight,
        live: summary.live,
        isLive: summary.live == .connected || summary.live == .unstable,
        statusText: card.visual.statusText,
        statusTone: card.visual.statusTone,
        fingerprintValue: summary.tofuFingerprint ?? words.notPinnedYet,
        activePairing: pcDetailActivePairing(summary: summary, openPairing: inputs.openPairing, words: words),
        capabilities: pcDetailCapabilities(summary, words: words),
        screen: pcDetailScreenForLoaded(summary: summary, inputs: inputs, words: words),
        yoursSlots: summary.boundSlotIds.count,
        elsewhereSlots: max(0, summary.otherSlots),
        maxSlots: capacity,
        slotsSummary: card.visual.slotsValue,
        slotsAccessibility: words.nOfNSlotsUsed(total, capacity),
        boundPads: boundPadsList(for: summary, slots: inputs.slots, capacity: capacity, words: words),
        bindablePads: pcDetailBindablePads(inputs.slots, excluding: summary.id),
        canBindController: showDetail && summary.hasRoomForAnotherSlot,
        appPicker: moonlightAppPicker(for: summary, facts: inputs.connectionsFacts.moonlight, words: words),
        primaryAction: card.commandSpec.primary,
        primaryLabel: card.visual.action?.title,
        primaryProminent: card.visual.action?.prominent ?? false,
        canDisconnect: card.commandSpec.canDisconnect,
        disconnectNote: pcDetailCastDisconnectNote(snapshot: snap, words: words),
        isPaired: card.commandSpec.isPaired,
        forgetConfirm: pcDetailForgetConfirmation(summary: summary, card: card, screenSnapshot: snap, words: words),
        commandSpec: card.commandSpec,
        streamQuality: showDetail ? pcDetailStreamQualityVisual(inputs, words: words) : nil,
        advanced: showDetail ? pcDetailAdvancedState(summary: summary, name: card.name, inputs: inputs, words: words) : nil
    )
    applyPcDetailStaticLabels(&state, words: words)
    return state
}

private func pcDetailStreamQualityVisual(_ inputs: PcDetailInputs, words: L10n) -> StreamSettingsOverrideVisual {
    streamSettingsOverrideVisual(
        override: inputs.pcStreamOverride,
        parent: inputs.globalStreamSettings,
        displayMetrics: inputs.displayMetrics,
        gate: inputs.hostCapabilities,
        sectionTitle: words.streamQualitySection,
        words: words
    )
}

private func applyPcDetailStaticLabels(_ state: inout PcDetailLoadedState, words: L10n) {
    state.editAddressLabel = words.editAddress
    state.fingerprintLabel = words.securityFingerprint
    state.bindControllerLabel = words.bindAController
    state.emptyPadsNote = words.noControllersBoundToThisPc
    state.disconnectLabel = words.disconnect
    state.forgetLabel = words.forget
}

private func pcDetailAdvancedState(
    summary: ConnectionSummary,
    name: String,
    inputs: PcDetailInputs,
    words: L10n
) -> PcDetailAdvancedState {
    PcDetailAdvancedState(
        sectionTitle: words.advancedSection,
        protocolLabel: words.protocolOverrideLabel,
        autoLabel: words.auto,
        satelliteLabel: words.satellite,
        moonlightLabel: words.sunshineApolloLabel,
        punktfunkLabel: words.punktfunkLabel,
        showsProtocolPicker: summary.availableProtocols.count > 1,
        availableProtocols: summary.availableProtocols,
        preferredProtocol: summary.preferredProtocol,
        macAddressLabel: words.macAddressLabel,
        macAddressPlaceholder: words.macAddressPlaceholder,
        initialMacAddress: summary.macAddress ?? "",
        clipboardSyncLabel: words.clipboardSyncLabel,
        clipboardSyncEnabled: inputs.clipboardSyncEnabled,
        swapCmdCtrlLabel: words.swapCmdCtrlLabel,
        swapCmdCtrlEnabled: inputs.swapCommandControl,
        powerTitle: words.powerSection,
        canSleep: summary.sleepSupported && summary.sleepAllowed && summary.live == .connected,
        sleepLabel: words.putPcToSleep,
        sleepConfirmTitle: words.putPcToSleepTitle(name),
        sleepConfirmMessage: words.putPcToSleepMessage(name),
        cancelLabel: words.cancel
    )
}

private func pcDetailScreenForLoaded(
    summary: ConnectionSummary,
    inputs: PcDetailInputs,
    words: L10n
) -> PcDetailScreenState? {
    pcDetailScreenState(
        summary: summary,
        snapshot: inputs.screenSnapshots[summary.id],
        remembered: inputs.rememberedScreenGrants[summary.id],
        isPlayWindowOpen: inputs.playWindowOpenConnectionId == summary.id,
        heldViewerTagHex: inputs.heldScreenViewerTagHex,
        words: words
    )
}

private func pcDetailActivePairing(
    summary: ConnectionSummary,
    openPairing: OpenPairing?,
    words: L10n
) -> PcDetailActivePairingState? {
    guard let open = openPairing, open.server.id == summary.id else { return nil }
    let name = serverTitle(open.server)
    let request = pairingRequestState(open.attempt, satelliteName: name, words: words)
    return PcDetailActivePairingState(
        title: words.pairWith(name),
        prompt: request?.approvePrompt ?? words.typePinOnSatellite(name),
        clientPinCells: request?.clientPinCells ?? Array(repeating: "", count: 4),
        statusText: request?.status ?? words.waitingForApproval,
        statusTone: request?.statusColor ?? DishTheme.muted,
        showPairingLabel: words.pair,
        cancelLabel: words.cancel,
        serverId: open.server.id
    )
}

private func pcDetailForgetConfirmation(
    summary: ConnectionSummary,
    card: HomePcCardModel,
    screenSnapshot: PcScreenSnapshot?,
    words: L10n
) -> ForgetPcConfirmation {
    let base = forgetPcConfirmation(id: summary.id, name: card.name, boundSlotNames: card.boundSlotNames, words: words)
    guard let castSuffix = pcDetailCastForgetSuffix(snapshot: screenSnapshot, words: words) else {
        return base
    }
    return ForgetPcConfirmation(
        id: base.id,
        title: base.title,
        message: paragraph(base.message, castSuffix),
        confirm: base.confirm,
        cancel: base.cancel
    )
}

private func pcDetailUdpPortText(_ summary: ConnectionSummary) -> String {
    guard summary.kind == .satellite,
          let port = summary.udpPort,
          port != CustomConnectionAddressParser.defaultSatelliteUdpPort else { return "" }
    return String(port)
}

private func pcDetailBindablePads(_ slots: [ControllerSlot], excluding connectionId: String) -> [PcDetailBindablePad] {
    slots
        .filter { $0.isConnected && $0.boundConnectionId != connectionId }
        .map { PcDetailBindablePad(id: $0.id, name: $0.name) }
}

private func pcDetailCapabilities(_ summary: ConnectionSummary, words: L10n) -> PcDetailCapabilities {
    let mouseValue: String
    let mouseTone: Color
    if summary.mouseControlGranted {
        mouseValue = words.allowed
        mouseTone = DishTheme.success
    } else if summary.mouseControlDenyReason == ProtocolConstants.hostDenyDisabledByHost {
        mouseValue = words.disabledOnPc
        mouseTone = DishTheme.warning
    } else {
        mouseValue = words.notSupported
        mouseTone = DishTheme.muted
    }
    let hapticOn = summary.hapticAudioAvailable
    let version = summary.settledProtocolVersion > 0 ? summary.settledProtocolVersion : ProtocolConstants.protocolVersion
    let backendWarn = summary.kind == .satellite && summary.backendUnavailable
    return PcDetailCapabilities(
        protocolText: words.protocolVersionLabel(version),
        backendLabel: backendWarn ? words.virtualControllers : nil,
        backendValue: backendWarn ? words.unavailableLabel : nil,
        backendTone: backendWarn ? DishTheme.warning : nil,
        mouseControlLabel: words.mouseControlLabel,
        mouseControlValue: mouseValue,
        mouseControlTone: mouseTone,
        hapticAudioLabel: words.hapticAudio,
        hapticAudioValue: hapticOn ? words.allowed : words.notSupported,
        hapticAudioTone: hapticOn ? DishTheme.success : DishTheme.muted
    )
}

private func boundPadsList(
    for summary: ConnectionSummary,
    slots: [ControllerSlot],
    capacity: Int,
    words: L10n
) -> [PcDetailBoundPad] {
    let byId = Dictionary(uniqueKeysWithValues: slots.map { ($0.id, $0) })
    return summary.boundSlotIds.enumerated().map { index, slotId in
        let slot = byId[slotId]
        let name = slot?.name ?? padName(fromSlotId: slotId)
        let emu = slot.map { emulatedTypeName($0.emulation, words: words) } ?? words.notSet
        return PcDetailBoundPad(
            id: slotId,
            name: name,
            slotText: words.slotNOfN(index + 1, capacity),
            emulatedAs: emu
        )
    }
}

private func moonlightAppPicker(
    for summary: ConnectionSummary,
    facts: MoonlightFacts,
    words: L10n
) -> AppPickerState? {
    guard summary.kind == .moonlight, let apps = facts.apps[summary.id], !apps.isEmpty else { return nil }
    let picked = facts.pickedApps[summary.id] ?? apps.first?.id ?? ""
    return AppPickerState(
        label: words.appToLaunch,
        options: apps.map { AppOption(id: $0.id, title: $0.title) },
        selection: picked,
        note: nil
    )
}

/// Live status suffix (1 Hz latency or retry countdown) for `PcDetailPage`'s
/// header leaf so the full detail page never re-evaluates on RTT ticks.
func pcDetailLiveStatusSuffix(
    connectionId: String,
    live: LinkState,
    telemetry: [String: HostLiveTelemetry],
    words: L10n = .app
) -> String? {
    let entry = telemetry[connectionId]
    if showsLatency(live), let ms = entry?.latencyMs {
        return "· \(words.latencyMs(Int(ms.rounded())))"
    }
    if live == .connecting || live == .unstable, let retry = entry?.retryInSeconds {
        return "· \(words.retryingInNSlotsHeld(retry))"
    }
    return nil
}

/// Compact live telemetry rows rendered inside `PcDetailTelemetryLeaf` (zero 1 Hz page churn).
func pcDetailLiveTelemetryRows(
    connectionId: String,
    isMoonlight: Bool,
    telemetry: [String: HostLiveTelemetry],
    words: L10n = .app
) -> [PcDetailTelemetryRow] {
    guard let entry = telemetry[connectionId] else { return [] }
    var rows: [PcDetailTelemetryRow] = []
    if let p50 = entry.latencyMs {
        let p50Text = words.latencyMs(Int(p50.rounded()))
        let value = entry.p99LatencyMs.map { words.latencyWithP99(p50Text, words.latencyMs(Int($0.rounded()))) } ?? p50Text
        rows.append(PcDetailTelemetryRow(id: "latency", label: words.latencyLabel, value: value))
    }
    if !isMoonlight, let proto = entry.settledProtocolVersion, proto > 0 {
        rows.append(PcDetailTelemetryRow(id: "protocol", label: words.protocolKey, value: words.protocolVersion(proto)))
    }
    if let active = entry.activeControllers {
        rows.append(PcDetailTelemetryRow(id: "controllers", label: words.activeControllersLabel, value: words.nPads(active)))
    }
    if !isMoonlight, let missed = entry.missedAcks {
        rows.append(PcDetailTelemetryRow(id: "missed", label: words.missedAcksLabel, value: String(missed)))
    }
    if isMoonlight, let reports = entry.moonlightReportsSent {
        rows.append(PcDetailTelemetryRow(id: "reports", label: words.reportsSentLabel, value: words.reportsCount(reports)))
    }
    return rows
}
