// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishEngine
import Foundation
import SwiftUI

/// Isolated live-rate context passed to `BindingRatesLeaf` so 4 Hz / 1 Hz
/// telemetry ticks never invalidate the parent Home card grid.
struct BindingCardLiveRatesContext: Equatable {
    let slotId: String
    let connectionId: String
    let isLive: Bool
    let pausedLabel: String
}

/// Pure model for one 340 pt Mac Binding card (`B1`–`B29`, D-88).
struct HomeBindingCardModel: Identifiable, Equatable {
    let id: String
    let name: String
    let statusSummary: String
    let copyableText: String
    let visual: BindingTileVisual
    let commandSpec: BindingCardCommandSpec
    let boundConnectionId: String
    let boundPcName: String
    let isStreaming: Bool
    let isConnected: Bool
    let ratesContext: BindingCardLiveRatesContext
}

/// Builds the pure Binding card model for a bound controller slot (connected or offline).
func homeBindingCard(_ slot: ControllerSlot, inputs: HomeInputs, words: L10n = .app) -> HomeBindingCardModel {
    let refusal = inputs.refusal(for: slot)
    let connectionId = slot.boundConnectionId ?? refusal?.connectionId ?? ""
    let bound = slot.boundStatus ?? inputs.connections.first { $0.id == connectionId }
    let pcName = bound.map { connectionTitle($0) } ?? words.pcMenu
    let path = inputs.surface.inputPaths[slot.id]
    let diagnosis = bindingDiagnosis(slot: slot, bound: bound, path: path, inputs: inputs, words: words)
    let slotFact = bindingSlotFact(slot: slot, bound: bound, isFull: diagnosis.isPcFull, isLive: diagnosis.isLive, words: words)
    let visual = BindingTileVisual(
        name: slot.name,
        routeDetail: words.routeToDestination(pcName),
        battery: slot.isConnected ? slot.battery.map { cardBatteryVisual($0, words: words) } : nil,
        statusMark: diagnosis.mark,
        statusText: diagnosis.statusText,
        statusTone: diagnosis.statusTone,
        fixLabel: diagnosis.fixLabel,
        emulateLabel: words.emulateAs,
        emulateValue: emulatedTypeName(refusal?.emulation ?? slot.emulation, words: words),
        emulateTone: DishTheme.onSurface,
        slotLabel: words.slotLabel,
        slotValue: slotFact.text,
        slotTone: slotFact.tone,
        ratesLabel: words.ratesLabel,
        pausedLabel: words.pausedLabel,
        isLive: diagnosis.isLive,
        primaryAction: diagnosis.primaryAction,
        editBindingLabel: words.editBinding,
        accessibilitySummary: "\(slot.name), \(words.routeToDestination(pcName)), \(diagnosis.statusText)"
    )
    return HomeBindingCardModel(
        id: slot.id,
        name: slot.name,
        statusSummary: "\(slot.name), \(diagnosis.statusText)",
        copyableText: "\(slot.name) \(words.routeToDestination(pcName))",
        visual: visual,
        commandSpec: diagnosis.commandSpec,
        boundConnectionId: connectionId,
        boundPcName: pcName,
        isStreaming: diagnosis.isLive,
        isConnected: slot.isConnected,
        ratesContext: bindingRatesContext(slot.id, connectionId, diagnosis, words)
    )
}

private func bindingRatesContext(
    _ slotId: String,
    _ connectionId: String,
    _ diagnosis: BindingDiagnosis,
    _ words: L10n
) -> BindingCardLiveRatesContext {
    BindingCardLiveRatesContext(slotId: slotId, connectionId: connectionId, isLive: diagnosis.isLive, pausedLabel: words.pausedLabel)
}

/// Computes the mono tabular live rates text (`500 Hz · 4 ms`) or `Paused` for `BindingRatesLeaf`.
func bindingCardLiveRates(
    context: BindingCardLiveRatesContext,
    telemetry: InputTelemetry,
    hostTelemetry: [String: HostLiveTelemetry],
    words: L10n = .app
) -> (text: String, isLive: Bool, help: String) {
    guard context.isLive else {
        return (context.pausedLabel, false, context.pausedLabel)
    }
    let hz = telemetry.pads[context.slotId]?.reportHz ?? 0
    if let latencyMs = hostTelemetry[context.connectionId]?.latencyMs {
        let roundedMs = Int(latencyMs.rounded())
        return (words.ratesHzAndMs(hz, words.latencyMs(roundedMs)), true, words.wireHelp)
    }
    return (words.hertz(hz), true, words.wireHelp)
}

// MARK: - Worst-first Binding status ladder (`contracts/binding-card.json`)

private struct BindingDiagnosis {
    let mark: CardStatusMark
    let statusText: String
    let statusTone: Color
    let fixLabel: String?
    let primaryAction: BindingTileVisual.PrimaryAction?
    let commandSpec: BindingCardCommandSpec
    let isLive: Bool
    let isPcFull: Bool
}

private struct FeatureProblem {
    let text: String
    let fixLabel: String?
    let fixCommand: BindingCardCommandSpec.Fix?
}

private func bindingDiagnosis(
    slot: ControllerSlot,
    bound: ConnectionSummary?,
    path: SlotInputPath?,
    inputs: HomeInputs,
    words: L10n
) -> BindingDiagnosis {
    if let critical = bindingCriticalDiagnosis(slot: slot, bound: bound, inputs: inputs, words: words) {
        return critical
    }
    let isLive = slot.isConnected && bound?.live == .connected
    if slot.isConnected,
       let problem = bindingFeatureDiagnosis(
           slot: slot,
           bound: bound,
           path: path,
           isLive: isLive,
           inputs: inputs,
           words: words
       )
    {
        return problem
    }
    if let waiting = bindingWaitingDiagnosis(slot: slot, bound: bound, registering: inputs.surface.controllerRegistering, words: words) {
        return waiting
    }
    return BindingDiagnosis(
        mark: .dot,
        statusText: words.streaming,
        statusTone: DishTheme.success,
        fixLabel: nil,
        primaryAction: nil,
        commandSpec: BindingCardCommandSpec(),
        isLive: isLive,
        isPcFull: false
    )
}

private func bindingCriticalDiagnosis(
    slot: ControllerSlot,
    bound: ConnectionSummary?,
    inputs: HomeInputs,
    words: L10n
) -> BindingDiagnosis? {
    if inputs.refusal(for: slot) != nil {
        return makeCriticalDiagnosis(
            mark: .cross,
            status: words.couldntApply,
            tone: DishTheme.error,
            primary: BindingTileVisual.PrimaryAction(title: words.tryAgain, symbol: "arrow.clockwise"),
            spec: BindingCardCommandSpec(primary: .tryAgain)
        )
    }
    guard let bound else { return nil }
    if bound.live == .stale {
        return makeCriticalDiagnosis(
            mark: .triangle,
            status: words.needsPairing,
            tone: DishTheme.warning,
            fix: words.pair,
            spec: BindingCardCommandSpec(fix: .pair)
        )
    }
    if bound.live == .unstable {
        return makeCriticalDiagnosis(
            mark: .triangle,
            status: words.stoppedResponding,
            tone: DishTheme.warning,
            fix: words.reconnect,
            spec: BindingCardCommandSpec(fix: .reconnect)
        )
    }
    if slot.isConnected, !bound.boundSlotIds.contains(slot.id), !bound.hasRoomForAnotherSlot {
        return makeCriticalDiagnosis(
            mark: .triangle,
            status: words.noFreeSlot,
            tone: DishTheme.warning,
            primary: BindingTileVisual.PrimaryAction(title: words.bindElsewhere, symbol: "arrow.triangle.branch"),
            spec: BindingCardCommandSpec(primary: .bindElsewhere),
            isPcFull: true
        )
    }
    return nil
}

private func makeCriticalDiagnosis(
    mark: CardStatusMark,
    status: String,
    tone: Color,
    fix: String? = nil,
    primary: BindingTileVisual.PrimaryAction? = nil,
    spec: BindingCardCommandSpec,
    isPcFull: Bool = false
) -> BindingDiagnosis {
    BindingDiagnosis(
        mark: mark,
        statusText: status,
        statusTone: tone,
        fixLabel: fix,
        primaryAction: primary,
        commandSpec: spec,
        isLive: false,
        isPcFull: isPcFull
    )
}

private func bindingWaitingDiagnosis(
    slot: ControllerSlot,
    bound: ConnectionSummary?,
    registering: Bool,
    words: L10n
) -> BindingDiagnosis? {
    if !slot.isConnected {
        return BindingDiagnosis(
            mark: .ring,
            statusText: words.waitingForController,
            statusTone: DishTheme.muted,
            fixLabel: nil,
            primaryAction: nil,
            commandSpec: BindingCardCommandSpec(),
            isLive: false,
            isPcFull: false
        )
    }
    if registering || bound?.live == .connecting {
        return BindingDiagnosis(
            mark: .spinner,
            statusText: words.checking,
            statusTone: DishTheme.primary,
            fixLabel: nil,
            primaryAction: nil,
            commandSpec: BindingCardCommandSpec(),
            isLive: false,
            isPcFull: false
        )
    }
    guard bound?.live == .connected else {
        return BindingDiagnosis(
            mark: .ring,
            statusText: words.waitingForPc,
            statusTone: DishTheme.muted,
            fixLabel: nil,
            primaryAction: nil,
            commandSpec: BindingCardCommandSpec(),
            isLive: false,
            isPcFull: false
        )
    }
    return nil
}

private func bindingFeatureDiagnosis(
    slot: ControllerSlot,
    bound: ConnectionSummary?,
    path: SlotInputPath?,
    isLive: Bool,
    inputs: HomeInputs,
    words: L10n
) -> BindingDiagnosis? {
    let problems = collectBindingFeatureProblems(slot: slot, bound: bound, path: path, inputs: inputs, words: words)
    guard let first = problems.first else { return nil }
    if problems.count >= 2 {
        return BindingDiagnosis(
            mark: .triangle,
            statusText: words.nProblems(problems.count),
            statusTone: DishTheme.warning,
            fixLabel: words.seeAll,
            primaryAction: nil,
            commandSpec: BindingCardCommandSpec(fix: .seeAll),
            isLive: isLive,
            isPcFull: false
        )
    }
    return BindingDiagnosis(
        mark: .triangle,
        statusText: first.text,
        statusTone: DishTheme.warning,
        fixLabel: first.fixLabel,
        primaryAction: nil,
        commandSpec: BindingCardCommandSpec(fix: first.fixCommand),
        isLive: isLive,
        isPcFull: false
    )
}

private func collectBindingFeatureProblems(
    slot: ControllerSlot,
    bound: ConnectionSummary?,
    path: SlotInputPath?,
    inputs: HomeInputs,
    words: L10n
) -> [FeatureProblem] {
    var list: [FeatureProblem] = []
    if path?.layoutGuessed == true {
        list.append(FeatureProblem(text: words.layoutGuessed, fixLabel: nil, fixCommand: nil))
    }
    let offersDirect = path?.source == .standard
        && (path?.picks.contains(.direct) == true || inputs.surface.directOffers.contains { $0.name == slot.name })
    if offersDirect {
        list.append(FeatureProblem(text: words.needsDirect, fixLabel: words.switchMenu, fixCommand: .switchToDirect))
    }
    if !inputs.micPermitted, slot.preferences.mic {
        list.append(FeatureProblem(text: words.microphoneNeedsAccess, fixLabel: words.allowMenu, fixCommand: .allow))
    }
    if slot.preferences.mic, slot.audioRoute == .noAudioFunction {
        list.append(FeatureProblem(text: words.microphoneNeedsUsb, fixLabel: nil, fixCommand: nil))
    }
    if slot.preferences.mic, bound?.kind == .satellite, slot.hostProbe?.mic == false {
        list.append(FeatureProblem(text: words.microphoneOffOnPc, fixLabel: nil, fixCommand: nil))
    }
    let effective = effectiveFlags(global: inputs.surface.forwarding, slot: slot.preferences)
    if slot.capabilities.hasMotion, effective.motion, motionIndicatorWarns(motionIndicator(slot, effective)) {
        list.append(FeatureProblem(text: words.motionStopped, fixLabel: words.seeWhy, fixCommand: .seeWhy))
    }
    if slot.audio?.playbackRefused == true, slot.preferences.speaker {
        list.append(FeatureProblem(text: words.speakerIsntPlaying, fixLabel: words.seeWhy, fixCommand: .seeWhy))
    }
    if bound?.mouseControlDenyReason == ProtocolConstants.hostDenyDisabledByHost, slot.preferences.touchpad == .mouse {
        list.append(FeatureProblem(text: words.mouseControlIsOff, fixLabel: nil, fixCommand: nil))
    }
    return list
}

private func bindingSlotFact(
    slot: ControllerSlot,
    bound: ConnectionSummary?,
    isFull: Bool,
    isLive: Bool,
    words: L10n
) -> (text: String, tone: Color) {
    let capacity = bound.map { hostSlotCapacity($0.kind, maxControllers: $0.maxControllers) } ?? SatelliteSlots.maxPerSatellite
    if isFull {
        return (words.pcFullNOfN(capacity, capacity), DishTheme.warning)
    }
    guard isLive, let bound else {
        return (words.waiting, DishTheme.muted)
    }
    let index = (bound.boundSlotIds.firstIndex(of: slot.id) ?? 0) + 1
    return (words.nOfN(index, capacity), DishTheme.onSurface)
}

/// Shared trailing battery visual for Binding and Controller cards.
func cardBatteryVisual(_ reading: BatteryReading, words: L10n = .app) -> CardBatteryVisual {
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
    return CardBatteryVisual(label: batteryChipText(reading, words: words), symbol: symbol, tone: tone)
}
