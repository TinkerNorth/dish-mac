// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishEngine
import Foundation
import SwiftUI

/// Narrow inputs for Home (V14: never reads `ShellFacts`).
struct HomeInputs {
    let slots: [ControllerSlot]
    let offlineSlots: [ControllerSlot]
    let connections: [ConnectionSummary]
    let surface: ControllerSurfaceFacts
    let pcFacts: ConnectionsFacts
    let micPermitted: Bool
    let rejected: [String: BindingTarget]
    let screenSnapshots: [String: PcScreenSnapshot]
    let rememberedScreenGrants: [String: RememberedScreenGrant]
    let sessionVisiblePlayIds: Set<String>
    let playWindowOpenConnectionId: String?
    let heldScreenViewerTagHex: String?
    let wakingConnectionIds: Set<String>
    let wakeStillWaitingConnectionIds: Set<String>
    let wakeFailedConnectionIds: Set<String>
    let selectedPlayDestinations: [String: String]

    init(
        slots: [ControllerSlot] = [],
        offlineSlots: [ControllerSlot] = [],
        connections: [ConnectionSummary] = [],
        surface: ControllerSurfaceFacts = ControllerSurfaceFacts(),
        pcFacts: ConnectionsFacts = ConnectionsFacts(),
        micPermitted: Bool = true,
        rejected: [String: BindingTarget] = [:],
        screenSnapshots: [String: PcScreenSnapshot] = [:],
        rememberedScreenGrants: [String: RememberedScreenGrant] = [:],
        sessionVisiblePlayIds: Set<String> = [],
        playWindowOpenConnectionId: String? = nil,
        heldScreenViewerTagHex: String? = nil,
        wakingConnectionIds: Set<String> = [],
        wakeStillWaitingConnectionIds: Set<String> = [],
        wakeFailedConnectionIds: Set<String> = [],
        selectedPlayDestinations: [String: String] = [:]
    ) {
        self.slots = slots
        self.offlineSlots = offlineSlots
        self.connections = connections
        self.surface = surface
        self.pcFacts = pcFacts
        self.micPermitted = micPermitted
        self.rejected = rejected
        self.screenSnapshots = screenSnapshots
        self.rememberedScreenGrants = rememberedScreenGrants
        self.sessionVisiblePlayIds = sessionVisiblePlayIds
        self.playWindowOpenConnectionId = playWindowOpenConnectionId
        self.heldScreenViewerTagHex = heldScreenViewerTagHex
        self.wakingConnectionIds = wakingConnectionIds
        self.wakeStillWaitingConnectionIds = wakeStillWaitingConnectionIds
        self.wakeFailedConnectionIds = wakeFailedConnectionIds
        self.selectedPlayDestinations = selectedPlayDestinations
    }

    func refusal(for slot: ControllerSlot) -> BindingTarget? {
        guard slot.isConnected, let failed = rejected[slot.id] else { return nil }
        if let bound = slot.boundConnectionId, bound != failed.connectionId {
            return nil
        }
        guard connections.contains(where: { $0.id == failed.connectionId }) else { return nil }
        return failed
    }
}

/// Pure model for one 340 pt hardware-focused Mac Controller card (`C1`–`C15`, D-88).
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
    let isConnected: Bool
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

struct HomePageState: Equatable {
    let playSectionTitle: String
    let playCards: [HomePlayCardModel]
    let bindingsSectionTitle: String
    let addBindingTitle: String?
    let controllersTitle: String
    let controllers: [HomeControllerCardModel]
    let connectionsTitle: String
    let connections: [HomePcCardModel]
    let forget: ForgetDialogState
    let bindings: [HomeBindingCardModel]
    let emptyBinding: HomeEmptyVisual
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
        let playCards = homePlayCardsForInputs(inputs, words: words)
        let slots = inputs.slots + inputs.offlineSlots
        let bound = slots.filter { $0.boundConnectionId != nil || inputs.refusal(for: $0) != nil }
        let bindings = bound.map { homeBindingCard($0, inputs: inputs, words: words) }
        let boundIds = Set(bound.map(\.id))
        let controllers = slots.filter { !boundIds.contains($0.id) }
            .sorted { $0.isConnected && !$1.isConnected }
            .map { controllerHardwareCard($0, surface: inputs.surface, words: words) }
        let available = homeConnections(inputs, bindings: bindings, words: words)
        let isEmpty = playCards.isEmpty && bindings.isEmpty && controllers.isEmpty && available.isEmpty
        let forget = forgetDialog(
            inputs.pcFacts.pendingForget,
            connections: inputs.connections,
            slots: slots,
            remembered: inputs.pcFacts.rememberedPads,
            words: words
        )
        let emptyBinding = HomeEmptyVisual(
            title: words.noActiveBindings,
            hint: words.connectControllerToPcToStart,
            action: words.addABinding
        )
        return HomePageState(
            playSectionTitle: words.play,
            playCards: playCards,
            bindingsSectionTitle: words.activeBindings,
            addBindingTitle: isEmpty ? nil : words.addABinding,
            controllersTitle: words.availableControllers,
            controllers: controllers,
            connectionsTitle: words.availableConnections,
            connections: available,
            forget: forget,
            bindings: bindings,
            emptyBinding: emptyBinding,
            footer: telemetryFooter(inputs.surface.telemetry, words: words)
        )
    }
}

private func homePlayCardsForInputs(_ inputs: HomeInputs, words: L10n) -> [HomePlayCardModel] {
    homePlayCards(
        connections: inputs.connections,
        snapshots: inputs.screenSnapshots,
        rememberedGrants: inputs.rememberedScreenGrants,
        sessionVisiblePlayIds: inputs.sessionVisiblePlayIds,
        playWindowOpenConnectionId: inputs.playWindowOpenConnectionId,
        heldViewerTagHex: inputs.heldScreenViewerTagHex,
        pairingInFlight: inputs.pcFacts.pairingInFlight.union(inputs.pcFacts.moonlight.pairingInFlight),
        moonlightApps: inputs.pcFacts.moonlight.apps,
        wakingConnectionIds: inputs.wakingConnectionIds,
        wakeStillWaitingConnectionIds: inputs.wakeStillWaitingConnectionIds,
        wakeFailedConnectionIds: inputs.wakeFailedConnectionIds,
        selectedPlayDestinations: inputs.selectedPlayDestinations,
        words: words
    )
}

private func homeConnections(_ inputs: HomeInputs, bindings: [HomeBindingCardModel], words: L10n) -> [HomePcCardModel] {
    let streaming = Dictionary(grouping: bindings.filter(\.isStreaming), by: \.boundConnectionId)
    let ranked = inputs.connections.compactMap { pc -> (pc: ConnectionSummary, rank: Int)? in
        switch pc.live {
        case .found: return pc.record == .none ? nil : (pc, -1)
        case .connected:
            guard pc.boundSlotIds.count + pc.otherSlots < pc.maxControllers else { return nil }
            let confirmed = streaming[pc.id]?.count { pc.boundSlotIds.contains($0.id) } ?? 0
            return (pc, confirmed)
        case .ready: return (pc, 0)
        case .saved, .connecting, .stale, .unstable: return (pc, -1)
        }
    }
    let ordered = ranked.sorted { $0.rank > $1.rank }.map(\.pc)
    let names = Dictionary(inputs.slots.map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })
    return connectionsPcCards(
        ordered,
        slotsById: names,
        facts: inputs.pcFacts,
        wakingIds: inputs.wakingConnectionIds,
        wakeStillWaitingIds: inputs.wakeStillWaitingConnectionIds,
        wakeFailedIds: inputs.wakeFailedConnectionIds,
        words: words
    )
}

func telemetryFooter(_ telemetry: InputTelemetry, words: L10n = .app) -> TelemetryFooterState {
    TelemetryFooterState(
        rates: words.eventsAndSends(telemetry.eventsPerSecond, telemetry.sendsPerSecond),
        total: words.totalSent(Int(clamping: telemetry.totalSent))
    )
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
