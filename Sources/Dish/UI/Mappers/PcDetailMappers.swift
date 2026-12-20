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
}

struct PcDetailBoundPad: Equatable, Identifiable {
    let id: String
    let name: String
    let slotText: String
    let emulatedAs: String
}

struct PcDetailCapabilities: Equatable {
    let protocolText: String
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
    let hasAddress: Bool
    let copyableText: String
    let isMoonlight: Bool
    let live: LinkState
    let statusText: String
    let statusTone: Color
    let fingerprintLabel: String
    let fingerprintValue: String
    let capabilities: PcDetailCapabilities
    let yoursSlots: Int
    let elsewhereSlots: Int
    let maxSlots: Int
    let slotsSummary: String
    let slotsAccessibility: String
    let boundPads: [PcDetailBoundPad]
    let emptyPadsNote: String
    let appPicker: AppPickerState?
    let primaryAction: PcCardCommandSpec.PrimaryAction?
    let primaryLabel: String?
    let primaryProminent: Bool
    let canDisconnect: Bool
    let disconnectLabel: String
    let isPaired: Bool
    let forgetLabel: String
    let forgetConfirm: ForgetPcConfirmation
    let commandSpec: PcCardCommandSpec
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
    let card = homePcCardModel(summary, slots: inputs.slots, pairingInFlight: pairingInFlight, words: words)
    let capacity = max(1, summary.maxControllers)
    let yours = summary.boundSlotIds.count
    let elsewhere = max(0, summary.otherSlots)
    let total = min(capacity, yours + elsewhere)
    let boundPads = boundPadsList(for: summary, slots: inputs.slots, capacity: capacity, words: words)
    let appPicker = moonlightAppPicker(for: summary, facts: inputs.connectionsFacts.moonlight, words: words)
    let loaded = PcDetailLoadedState(
        id: summary.id,
        name: card.name,
        kindLabel: card.visual.kindLabel,
        address: summary.address,
        hasAddress: !summary.address.isEmpty,
        copyableText: summary.address.isEmpty ? card.name : summary.address,
        isMoonlight: summary.kind == .moonlight,
        live: summary.live,
        statusText: card.visual.statusText,
        statusTone: card.visual.statusTone,
        fingerprintLabel: words.securityFingerprint,
        fingerprintValue: summary.tofuFingerprint ?? words.notPinnedYet,
        capabilities: pcDetailCapabilities(summary, words: words),
        yoursSlots: yours,
        elsewhereSlots: elsewhere,
        maxSlots: capacity,
        slotsSummary: card.visual.slotsValue,
        slotsAccessibility: words.nOfNSlotsUsed(total, capacity),
        boundPads: boundPads,
        emptyPadsNote: words.noControllersBoundToThisPc,
        appPicker: appPicker,
        primaryAction: card.commandSpec.primary,
        primaryLabel: card.visual.action?.title,
        primaryProminent: card.visual.action?.prominent ?? false,
        canDisconnect: card.commandSpec.canDisconnect,
        disconnectLabel: words.disconnect,
        isPaired: card.commandSpec.isPaired,
        forgetLabel: words.forget,
        forgetConfirm: forgetPcConfirmation(id: summary.id, name: card.name, boundSlotNames: card.boundSlotNames, words: words),
        commandSpec: card.commandSpec
    )
    return .loaded(loaded)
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
    return PcDetailCapabilities(
        protocolText: words.protocolVersionLabel(ProtocolConstants.protocolVersion),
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
