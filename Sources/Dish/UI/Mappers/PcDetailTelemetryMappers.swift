// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishEngine
import Foundation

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

func detailShowOnState(
    state: ScreenStateResponse?,
    snapshot: PcScreenSnapshot?,
    isPlayWindowOpen: Bool,
    words: L10n
) -> PcDetailShowOnState {
    let choice: PcDetailShowOnChoice
    let currentText: String
    switch state?.video ?? ScreenVideoPlace.none {
    case .none:
        choice = .off
        currentText = words.off
    case .selfDevice:
        if isPlayWindowOpen {
            choice = .thisMac
            currentText = words.thisMac
        } else {
            choice = .off
            currentText = words.off
        }
    case let .cast(target, name, _):
        choice = .cast(id: target, name: name)
        currentText = name
    case .other:
        choice = .onAnotherDevice
        currentText = words.onAnotherDevice
    }
    let targets = snapshot?.targets ?? []
    let searching = snapshot?.targetsSearching ?? false
    let targetsStatus: String? = searching ? words.lookingForTvs : (targets.isEmpty ? words.noTvsFound : nil)
    return PcDetailShowOnState(
        label: words.showOn,
        currentValueText: currentText,
        currentChoice: choice,
        offLabel: words.off,
        thisMacLabel: words.thisMac,
        onAnotherDeviceLabel: words.onAnotherDevice,
        targets: targets,
        targetsStatusText: targetsStatus
    )
}

func detailSoundState(
    access: ScreenAccessFacts,
    state: ScreenStateResponse?,
    isPlayWindowOpen: Bool,
    words: L10n
) -> PcDetailSoundState {
    let video = state?.video ?? ScreenVideoPlace.none
    let showingHere = video == .selfDevice && isPlayWindowOpen
    let showingAnywhere = video != ScreenVideoPlace.none && (video != .selfDevice || isPlayWindowOpen)
    let route = state?.audio.route
    let on = state?.audio.on ?? .none
    let choice: PcDetailSoundChoice
    let currentText: String
    switch (route, on) {
    case (.off, _):
        choice = .off
        currentText = words.off
    case (.device, .selfDevice):
        choice = .thisMac
        currentText = words.thisMac
    case (.device, .other):
        choice = .onAnotherDevice
        currentText = words.onAnotherDevice
    default:
        choice = .withScreen
        currentText = words.withTheScreen
    }
    return PcDetailSoundState(
        label: words.soundLabel,
        isSupported: access.hostSoundSupported,
        unsupportedText: words.soundNotSupported,
        unsupportedHint: words.openSettingsInSatelliteHint,
        currentChoice: choice,
        currentValueText: currentText,
        withScreenLabel: words.withTheScreen,
        thisMacLabel: words.thisMac,
        offLabel: words.off,
        onAnotherDeviceLabel: words.onAnotherDevice,
        showsWithScreen: true,
        showsThisMac: !showingHere,
        showsOff: showingAnywhere || on == .selfDevice
    )
}
