// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishEngine
import Foundation
import SwiftUI

/// Narrow inputs for Home (V14: never reads `ShellFacts`).
struct HomeInputs {
    let slots: [ControllerSlot]
    let connections: [ConnectionSummary]
    let discovered: [ConnectionSummary]
    let surface: ControllerSurfaceFacts
    let pairingInFlight: Set<String>
    let connectionsFacts: ConnectionsFacts
    var micPermitted = true

    init(
        slots: [ControllerSlot] = [],
        connections: [ConnectionSummary] = [],
        discovered: [ConnectionSummary] = [],
        surface: ControllerSurfaceFacts = ControllerSurfaceFacts(),
        pairingInFlight: Set<String> = [],
        connectionsFacts: ConnectionsFacts = ConnectionsFacts(),
        micPermitted: Bool = true
    ) {
        self.slots = slots
        self.connections = connections
        self.discovered = discovered
        self.surface = surface
        self.pairingInFlight = pairingInFlight
        self.connectionsFacts = connectionsFacts
        self.micPermitted = micPermitted
    }
}

enum HomeEmptyPcBanner: Equatable {
    case priming(PrimingCardState)
    case denied(title: String, message: String, settings: SettingsLinkState)
    case scanning(String)
    case none
}

/// Pure model for one 340 pt Mac controller card (C1–C31, mac.md).
struct HomeControllerCardModel: Identifiable, Equatable {
    let id: String
    let name: String
    let statusSummary: String
    let copyableText: String
    let visual: ControllerTileVisual
    let commandSpec: ControllerCardCommandSpec
    let boundConnectionId: String?
    let boundPcName: String?
    let isStreaming: Bool
    let hasMotion: Bool
}

struct HomeEmptyVisual: Equatable {
    let title: String
    let hint: String
    let action: String
}

struct TelemetryFooterState: Equatable {
    let rates: String
    let total: String
}

/// Home's 2-section 340 pt card dashboard (Controllers + PCs, D-40, D-49, D-51).
struct HomePageState: Equatable {
    let controllersSectionTitle: String
    let pcsSectionTitle: String
    let manageConnectionsTitle: String?
    let customConnectionTitle: String
    let emptyPcBanner: HomeEmptyPcBanner
    let controllers: [HomeControllerCardModel]
    let pcs: [HomePcCardModel]
    let emptyController: HomeEmptyVisual
    let emptyPc: HomeEmptyVisual
    let footer: TelemetryFooterState
}

/// Confirmation text when Unbinding a live streaming controller (D-71).
struct UnbindConfirmation: Equatable {
    let slotId: String
    let title: String
    let message: String
    let confirm: String
    let cancel: String
}

func unbindConfirmation(slotId: String, controllerName: String, pcName: String?, words: L10n = .app) -> UnbindConfirmation {
    UnbindConfirmation(
        slotId: slotId,
        title: words.unbindTitle(controllerName),
        message: words.unbindLiveBody(controllerName, pcName ?? words.pcMenu),
        confirm: words.unbindMenu,
        cancel: words.cancel
    )
}

func forgetDialogTitle(_ forget: ForgetPcConfirmation?) -> String {
    forget?.title ?? ""
}

func unbindDialogTitle(_ unbind: UnbindConfirmation?) -> String {
    unbind?.title ?? ""
}

func homePageState(_ inputs: HomeInputs, words: L10n = .app) -> HomePageState {
    PerfSignposts.withInterval("Mapper.HomePage") {
        let controllers = inputs.slots.map { homeControllerCard($0, inputs: inputs, words: words) }
        let orderedPcs = inputs.connections + inputs.discovered
        let moonlightPairingInFlight = inputs.connectionsFacts.moonlight.pairingInFlight
        let slotsById = Dictionary(inputs.slots.map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })
        let pcs = orderedPcs.map {
            homePcCardModel(
                $0,
                slotsById: slotsById,
                pairingInFlight: inputs.pairingInFlight.contains($0.id) || moonlightPairingInFlight.contains($0.id),
                words: words
            )
        }
        return HomePageState(
            controllersSectionTitle: words.controllers,
            pcsSectionTitle: words.pcsTitle,
            manageConnectionsTitle: orderedPcs.isEmpty ? nil : words.manageConnections,
            customConnectionTitle: words.customConnection,
            emptyPcBanner: homeEmptyPcBanner(orderedPcs: orderedPcs, facts: inputs.connectionsFacts, words: words),
            controllers: controllers,
            pcs: pcs,
            emptyController: HomeEmptyVisual(
                title: words.noControllersYet,
                hint: words.wiredOrBluetooth,
                action: words.addAController
            ),
            emptyPc: HomeEmptyVisual(
                title: words.noPcsYet,
                hint: words.installSatelliteOrAddMoonlight,
                action: words.addAConnection
            ),
            footer: telemetryFooter(inputs.surface.telemetry, words: words)
        )
    }
}

private func homeEmptyPcBanner(
    orderedPcs: [ConnectionSummary],
    facts: ConnectionsFacts,
    words: L10n
) -> HomeEmptyPcBanner {
    guard orderedPcs.isEmpty else { return .none }
    if let priming = primingCard(facts, words: words) {
        return .priming(priming)
    }
    if facts.localNetworkDenied {
        return .denied(
            title: words.noPcsYet,
            message: words.localNetworkDenied,
            settings: SettingsLinkState(
                title: words.openSystemSettings,
                url: URL(string: DishLinks.localNetworkSettings)
            )
        )
    }
    if facts.discoveryActive || facts.scanning {
        return .scanning(words.lookingForPcsOnYourNetwork)
    }
    return .none
}

func telemetryFooter(_ telemetry: InputTelemetry, words: L10n = .app) -> TelemetryFooterState {
    TelemetryFooterState(
        rates: words.eventsAndSends(telemetry.eventsPerSecond, telemetry.sendsPerSecond),
        total: words.totalSent(Int(clamping: telemetry.totalSent))
    )
}

func homeControllerLiveRates(
    slotId: String,
    hasMotion: Bool,
    telemetry: InputTelemetry,
    words: L10n = .app
) -> (padRate: String, motionRate: String?) {
    let rates = telemetry.pads[slotId]
    let padHz = rateText(rates?.reportHz ?? 0)
    let motionHz = hasMotion ? rateText(rates?.motionHz ?? 0) : nil
    return (padHz, motionHz)
}

func homeControllerCard(_ slot: ControllerSlot, inputs: HomeInputs, words: L10n = .app) -> HomeControllerCardModel {
    let path = inputs.surface.inputPaths[slot.id]
    let diagnosis = controllerDiagnosis(slot, path: path, inputs: inputs, words: words)
    let boundPc = slot.boundStatus.map { connectionTitle($0) }
    let isBound = slot.boundConnectionId != nil
    let isStreaming = slot.boundStatus.map { $0.live == .connected || $0.live == .unstable } ?? false
    let rates = inputs.surface.telemetry.pads[slot.id]
    let padHz = rateText(rates?.reportHz ?? 0)
    let motionHz = slot.capabilities.hasMotion ? rateText(rates?.motionHz ?? 0) : nil
    let sendsToTone = isBound ? diagnosis.sendsToTone : DishTheme.muted
    let visual = ControllerTileVisual(
        name: slot.name,
        connectionDetail: controllerConnectionDetail(slot, path: path, words: words),
        battery: slot.battery.map { controllerBatteryVisual($0, words: words) },
        statusText: diagnosis.statusText,
        statusTone: diagnosis.statusTone,
        fixLabel: diagnosis.fixLabel,
        sendsToLabel: words.sendsToLabel,
        sendsToValue: boundPc ?? words.notSet,
        sendsToTone: sendsToTone,
        emulateLabel: words.emulateAs,
        emulateValue: isBound ? emulatedTypeName(slot.emulation, words: words) : words.notSet,
        emulateTone: isBound ? DishTheme.onSurface : DishTheme.muted,
        ratesLabel: words.ratesLabel,
        padRate: padHz,
        padRateHelp: words.controllerReportRateHelp,
        motionRate: motionHz,
        motionRateHelp: words.motionReportRateHelp,
        keyAction: diagnosis.keyAction,
        configureLabel: words.configureBinding,
        showsConfigure: isBound,
        accessibilitySummary: "\(slot.name), \(diagnosis.statusText)"
    )
    return HomeControllerCardModel(
        id: slot.id,
        name: slot.name,
        statusSummary: "\(slot.name), \(diagnosis.statusText)",
        copyableText: slot.name,
        visual: visual,
        commandSpec: diagnosis.commandSpec,
        boundConnectionId: slot.boundConnectionId,
        boundPcName: boundPc,
        isStreaming: isStreaming,
        hasMotion: slot.capabilities.hasMotion
    )
}

private struct ControllerCardDiagnosis {
    let statusText: String
    let statusTone: Color
    let sendsToTone: Color
    let fixLabel: String?
    let keyAction: ControllerTileVisual.ButtonVisual?
    let commandSpec: ControllerCardCommandSpec
}

private func controllerDiagnosis(
    _ slot: ControllerSlot,
    path: SlotInputPath?,
    inputs: HomeInputs,
    words: L10n
) -> ControllerCardDiagnosis {
    guard let bound = slot.boundStatus else {
        return ControllerCardDiagnosis(
            statusText: words.notBound,
            statusTone: DishTheme.muted,
            sendsToTone: DishTheme.muted,
            fixLabel: nil,
            keyAction: ControllerTileVisual.ButtonVisual(title: words.bindMenu, symbol: "link", prominent: true),
            commandSpec: ControllerCardCommandSpec(bound: false, fix: nil, keyAction: .bind)
        )
    }
    if let linkDiag = controllerLinkDiagnosis(bound, registering: inputs.surface.controllerRegistering, words: words) {
        return linkDiag
    }
    if let warningDiag = controllerWarningDiagnosis(slot, bound: bound, path: path, inputs: inputs, words: words) {
        return warningDiag
    }
    return ControllerCardDiagnosis(
        statusText: words.streaming,
        statusTone: DishTheme.success,
        sendsToTone: DishTheme.success,
        fixLabel: nil,
        keyAction: nil,
        commandSpec: ControllerCardCommandSpec(bound: true, fix: nil, keyAction: nil)
    )
}

private func controllerLinkDiagnosis(
    _ bound: ConnectionSummary,
    registering: Bool,
    words: L10n
) -> ControllerCardDiagnosis? {
    if registering {
        return ControllerCardDiagnosis(
            statusText: words.applyingEllipsis,
            statusTone: DishTheme.primary,
            sendsToTone: DishTheme.primary,
            fixLabel: nil,
            keyAction: nil,
            commandSpec: ControllerCardCommandSpec(bound: true)
        )
    }
    switch bound.live {
    case .connecting:
        return ControllerCardDiagnosis(
            statusText: words.waiting,
            statusTone: DishTheme.primary,
            sendsToTone: DishTheme.primary,
            fixLabel: nil,
            keyAction: nil,
            commandSpec: ControllerCardCommandSpec(bound: true)
        )
    case .unstable:
        return ControllerCardDiagnosis(
            statusText: words.stoppedResponding,
            statusTone: DishTheme.warning,
            sendsToTone: DishTheme.warning,
            fixLabel: nil,
            keyAction: nil,
            commandSpec: ControllerCardCommandSpec(bound: true)
        )
    case .saved, .ready, .stale, .found:
        return ControllerCardDiagnosis(
            statusText: words.notStreaming,
            statusTone: DishTheme.muted,
            sendsToTone: DishTheme.muted,
            fixLabel: nil,
            keyAction: nil,
            commandSpec: ControllerCardCommandSpec(bound: true)
        )
    case .connected:
        return nil
    }
}

private func controllerWarningDiagnosis(
    _ slot: ControllerSlot,
    bound: ConnectionSummary,
    path: SlotInputPath?,
    inputs: HomeInputs,
    words: L10n
) -> ControllerCardDiagnosis? {
    if !inputs.micPermitted, slot.preferences.mic {
        return ControllerCardDiagnosis(
            statusText: words.microphoneNeedsAccess,
            statusTone: DishTheme.warning,
            sendsToTone: DishTheme.success,
            fixLabel: words.allowMenu,
            keyAction: nil,
            commandSpec: ControllerCardCommandSpec(bound: true, fix: .allow)
        )
    }
    if bound.mouseControlDenyReason == ProtocolConstants.hostDenyDisabledByHost, slot.preferences.touchpad == .mouse {
        return ControllerCardDiagnosis(
            statusText: words.mouseControlIsOff,
            statusTone: DishTheme.warning,
            sendsToTone: DishTheme.success,
            fixLabel: nil,
            keyAction: nil,
            commandSpec: ControllerCardCommandSpec(bound: true)
        )
    }
    if path?.source == .standard, inputs.surface.directOffers.contains(where: { $0.name == slot.name }) {
        return ControllerCardDiagnosis(
            statusText: words.playerLedsNeedDirect,
            statusTone: DishTheme.warning,
            sendsToTone: DishTheme.success,
            fixLabel: words.useDirect,
            keyAction: nil,
            commandSpec: ControllerCardCommandSpec(bound: true, fix: .useDirect)
        )
    }
    return nil
}

private func controllerConnectionDetail(_ slot: ControllerSlot, path: SlotInputPath?, words: L10n) -> String {
    guard let path else { return padFamilyName(slot.family) }
    switch path.source {
    case .direct: return words.usbDirect
    case .standard: return words.usbStandard
    }
}

private func controllerBatteryVisual(_ reading: BatteryReading, words: L10n) -> ControllerTileVisual.Battery {
    let level = reading.level ?? 100
    let low = reading.state == .discharging && level <= 20
    let critical = reading.state == .discharging && level <= 10
    let tone = critical ? DishTheme.error : (low ? DishTheme.warning : DishTheme.muted)
    let symbol = if reading.state == .charging {
        "battery.100percent.bolt"
    } else if level >= 88 {
        "battery.100percent"
    } else if level >= 63 {
        "battery.75percent"
    } else if level >= 38 {
        "battery.50percent"
    } else if level >= 15 {
        "battery.25percent"
    } else {
        "battery.0percent"
    }
    return ControllerTileVisual.Battery(label: batteryChipText(reading, words: words), symbol: symbol, tone: tone)
}

/// Shared helpers kept for Controllers / Connections / Setup mappers.
func rateText(_ hz: Int) -> String {
    "\(hz) Hz"
}

func padNodeDetail(_ slot: ControllerSlot, words: L10n = .app) -> String {
    let family = padFamilyName(slot.family)
    guard let battery = slot.battery else { return family }
    return "\(family) · \(batteryChipText(battery, words: words))"
}

func hostSlotCapacity(_ kind: ConnectionKind, maxControllers: Int? = nil) -> Int {
    if let maxControllers, maxControllers > 0 {
        return maxControllers
    }
    switch kind {
    case .satellite: return SatelliteSlots.maxPerSatellite
    case .moonlight: return MoonlightProtocol.maxPads
    case .bluetooth: return 1
    }
}

/// The battery as a chip's word: full, rising while it charges, else its level.
func batteryChipText(_ reading: BatteryReading, words: L10n = .app) -> String {
    switch (reading.state, reading.level) {
    case (.full, _): words.batteryFull
    case let (.charging, level?): words.batteryPercentRising(level)
    case let (.discharging, level?), let (.unknown, level?): words.batteryPercent(level)
    case (.charging, nil): words.batteryCharging
    case (.discharging, nil), (.unknown, nil): words.batteryLevelUnknown
    }
}

/// What a strip chip's click asks for: one of the controller's own
/// switches, or its microphone's mute.
enum SlotChipAction: Equatable {
    case setSwitch(SlotSwitch, on: Bool)
    case setMicMuted(Bool)
}

func stripChips(
    _ slot: ControllerSlot,
    global: ForwardingFlags,
    micPermitted: Bool,
    words: L10n = .app
) -> [StripChip<SlotChipAction>] {
    let type = StripChip<SlotChipAction>(
        id: "type",
        text: words.emulatedAs(emulatedTypeName(slot.emulation, words: words)),
        look: CapabilityChipLook(ink: DishTheme.primary, on: true, absent: false),
        help: words.emulateAs,
        action: nil
    )
    let switches = capabilityChips(for: slot, global, micPermitted: micPermitted, words: words).map { chip in
        let action = chip.toggle ? chip.switch.map { SlotChipAction.setSwitch($0, on: !chip.on) } : nil
        return StripChip(id: chip.label, text: chip.label, look: capabilityChipLook(chip), help: chip.help, action: action)
    }
    let mic = micStatusChip(slot, words: words).map { chip in
        StripChip<SlotChipAction>(
            id: chip.label,
            text: chip.label,
            look: capabilityChipLook(chip),
            help: chip.help,
            action: .setMicMuted(!slot.micMuted)
        )
    }
    let lamp = micLampChip(slot, words: words).map { chip in
        StripChip<SlotChipAction>(id: chip.label, text: chip.label, look: capabilityChipLook(chip), help: chip.help, action: nil)
    }
    return [type] + switches + [mic, lamp].compactMap(\.self)
}
