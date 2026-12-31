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
    let showsMotion: Bool
    let pausedLabel: String
}

/// Pure model for one 340 pt Mac Binding card (`B1`–`B29`, D-89).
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
        emulateLabel: words.emulateAs,
        emulateValue: emulatedTypeName(refusal?.emulation ?? slot.emulation, words: words),
        emulateTone: diagnosis.isLive ? DishTheme.onSurface : DishTheme.muted,
        features: bindingFeatures(slot, inputs: inputs, live: diagnosis.isLive, destination: pcName, words: words),
        slotLabel: words.slotLabel,
        slotValue: slotFact.text,
        slotTone: slotFact.tone,
        ratesLabel: words.ratesLabel,
        isLive: diagnosis.isLive,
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
        ratesContext: bindingRatesContext(slot, connectionId, diagnosis, words)
    )
}

private func bindingRatesContext(
    _ slot: ControllerSlot,
    _ connectionId: String,
    _ diagnosis: BindingDiagnosis,
    _ words: L10n
) -> BindingCardLiveRatesContext {
    BindingCardLiveRatesContext(
        slotId: slot.id,
        connectionId: connectionId,
        isLive: diagnosis.isLive,
        showsMotion: slot.capabilities.hasMotion,
        pausedLabel: words.pausedLabel
    )
}

struct BindingRateItem: Identifiable {
    let title: String
    let symbol: String?
    let value: String

    var id: String {
        title
    }
}

struct BindingCardReadout {
    let text: String
    let isLive: Bool
    let help: String
    let items: [BindingRateItem]
}

/// Computes the mono tabular live rates text (`500 Hz · 250 Hz · 4 ms`) or `Paused` for `BindingRatesLeaf`.
func bindingCardLiveRates(
    context: BindingCardLiveRatesContext,
    telemetry: InputTelemetry,
    hostTelemetry: [String: HostLiveTelemetry],
    words: L10n = .app
) -> BindingCardReadout {
    guard context.isLive else {
        return BindingCardReadout(text: context.pausedLabel, isLive: false, help: context.pausedLabel, items: [])
    }
    var parts: [BindingRateItem] = []
    if let reading = telemetry.pads[context.slotId] {
        parts.append(BindingRateItem(title: words.inputSection, symbol: "gamecontroller.fill", value: words.hertz(reading.reportHz)))
        if context.showsMotion {
            parts.append(BindingRateItem(title: words.motion, symbol: "gyroscope", value: words.hertz(reading.motionHz)))
        }
    }
    if let ms = hostTelemetry[context.connectionId]?.latencyMs {
        parts.append(BindingRateItem(title: words.latencyLabel, symbol: nil, value: words.latencyMs(Int(ms.rounded()))))
    }
    let text = parts.map(\.value).joined(separator: " · ")
    let help = parts.map { "\($0.title) \($0.value)" }.joined(separator: ", ")
    return BindingCardReadout(text: parts.isEmpty ? "–" : text, isLive: true, help: parts.isEmpty ? "–" : help, items: parts)
}

// MARK: - Worst-first Binding status ladder (`contracts/binding-card.json`)

private struct BindingDiagnosis {
    let mark: CardStatusMark
    let statusText: String
    let statusTone: Color
    let commandSpec: BindingCardCommandSpec
    let isLive: Bool
    let isPcFull: Bool
}

private struct FeatureProblem {
    let text: String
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
            spec: BindingCardCommandSpec(primary: .tryAgain)
        )
    }
    guard let bound else { return nil }
    if bound.live.needsPairing {
        return makeCriticalDiagnosis(
            mark: .triangle,
            status: words.needsPairing,
            tone: DishTheme.warning,
            spec: BindingCardCommandSpec(fix: .pair)
        )
    }
    if bound.live == .unstable {
        return makeCriticalDiagnosis(
            mark: .triangle,
            status: words.stoppedResponding,
            tone: DishTheme.warning,
            spec: BindingCardCommandSpec(fix: .reconnect)
        )
    }
    if slot.isConnected, bound.live == .connected, !bound.boundSlotIds.contains(slot.id),
       bound.boundSlotIds.count + bound.otherSlots >= bound.maxControllers
    {
        return makeCriticalDiagnosis(
            mark: .triangle,
            status: words.noFreeSlot,
            tone: DishTheme.warning,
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
    spec: BindingCardCommandSpec,
    isPcFull: Bool = false
) -> BindingDiagnosis {
    BindingDiagnosis(
        mark: mark,
        statusText: status,
        statusTone: tone,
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
            commandSpec: BindingCardCommandSpec(fix: .seeAll),
            isLive: isLive,
            isPcFull: false
        )
    }
    return BindingDiagnosis(
        mark: .triangle,
        statusText: first.text,
        statusTone: DishTheme.warning,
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
        list.append(FeatureProblem(text: words.layoutGuessed, fixCommand: nil))
    }
    let offersDirect = path?.source == .standard
        && (path?.picks.contains(.direct) == true || inputs.surface.directOffers.contains { $0.name == slot.name })
    if offersDirect {
        list.append(FeatureProblem(text: words.needsDirect, fixCommand: .switchToDirect))
    }
    if !inputs.micPermitted, slot.preferences.mic {
        list.append(FeatureProblem(text: words.microphoneNeedsAccess, fixCommand: .allow))
    }
    if slot.preferences.mic, slot.audioRoute == .noAudioFunction {
        list.append(FeatureProblem(text: words.microphoneNeedsUsb, fixCommand: nil))
    }
    if slot.preferences.mic, bound?.kind == .satellite, slot.hostProbe?.mic == false {
        list.append(FeatureProblem(text: words.microphoneOffOnPc, fixCommand: nil))
    }
    let effective = effectiveFlags(global: inputs.surface.forwarding, slot: slot.preferences)
    if slot.capabilities.hasMotion, effective.motion, motionIndicatorWarns(motionIndicator(slot, effective)) {
        list.append(FeatureProblem(text: words.motionStopped, fixCommand: .seeWhy))
    }
    if slot.audio?.playbackRefused == true, slot.preferences.speaker {
        list.append(FeatureProblem(text: words.speakerIsntPlaying, fixCommand: .seeWhy))
    }
    if bound?.mouseControlDenyReason == ProtocolConstants.hostDenyDisabledByHost, slot.preferences.touchpad == .mouse {
        list.append(FeatureProblem(text: words.mouseControlIsOff, fixCommand: nil))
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
    guard isLive, let bound, let index = bound.boundSlotIds.firstIndex(of: slot.id) else { return (words.waiting, DishTheme.muted) }
    return (words.nOfN(index + 1, capacity), DishTheme.onSurface)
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
