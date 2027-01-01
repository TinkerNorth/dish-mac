// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishEngine
import Foundation
import SwiftUI

/// Structural context passed to `PcCardSessionValueLeaf` so 1 Hz latency and
/// retry countdowns update only the single value leaf without rebuilding cards.
struct PcCardLiveSessionContext: Equatable {
    let live: LinkState
    let showsLatency: Bool
    let lastCloseReason: CloseReason?
    let baseText: String
    let baseTone: Color
}

/// Pure model for one 340 pt Mac PC card (P1–P29, mac.md) driving both
/// visual rendering and D-49/D-50/D-52 commands from one source of truth.
struct HomePcCardModel: Identifiable, Equatable {
    let id: String
    let name: String
    let statusSummary: String
    let copyableText: String
    let visual: PcTileVisual
    let sessionLiveContext: PcCardLiveSessionContext
    let commandSpec: PcCardCommandSpec
    let boundSlotNames: [String]
}

/// Builds a PC card model (P1–P29) from a `ConnectionSummary` and active pairing state.
func homePcCardModel(
    _ summary: ConnectionSummary,
    slots: [ControllerSlot],
    pairingInFlight: Bool = false,
    isWaking: Bool = false,
    wakeStillWaiting: Bool = false,
    wakeFailed: Bool = false,
    words: L10n = .app
) -> HomePcCardModel {
    let slotsById = Dictionary(slots.map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })
    return homePcCardModel(
        summary,
        slotsById: slotsById,
        pairingInFlight: pairingInFlight,
        isWaking: isWaking,
        wakeStillWaiting: wakeStillWaiting,
        wakeFailed: wakeFailed,
        words: words
    )
}

/// Builds a PC card model reusing a pre-indexed `slotId -> name` map so mapping
/// 100+ PC cards never rebuilds the slot dictionary per card.
func homePcCardModel(
    _ summary: ConnectionSummary,
    slotsById: [String: String],
    pairingInFlight: Bool = false,
    isWaking: Bool = false,
    wakeStillWaiting: Bool = false,
    wakeFailed: Bool = false,
    words: L10n = .app
) -> HomePcCardModel {
    let name = connectionTitle(summary)
    let isMoonlight = summary.kind == .moonlight
    let kindLabel = isMoonlight ? (summary.vendor?.displayName ?? words.moonlightHost) : words.satellite
    let diagnosis = pcCardDiagnosis(
        summary,
        pairingInFlight: pairingInFlight,
        isWaking: isWaking,
        wakeStillWaiting: wakeStillWaiting,
        wakeFailed: wakeFailed,
        words: words
    )
    let boundNames = summary.boundSlotIds.map { slotsById[$0] ?? padName(fromSlotId: $0) }
    let slotsLine = pcSlotsLine(summary, words: words)
    let visual = PcTileVisual(
        name: name,
        kindLabel: kindLabel,
        address: summary.address,
        isMoonlight: isMoonlight,
        statusText: diagnosis.statusText,
        statusTone: diagnosis.statusTone,
        action: diagnosis.action,
        slotsLabel: words.slotsLabel,
        slotsValue: slotsLine.value,
        slotsTone: slotsLine.tone,
        sessionLabel: diagnosis.secondLabel,
        sessionValue: diagnosis.secondValue,
        sessionTone: diagnosis.secondTone,
        accessibilitySummary: "\(name), \(diagnosis.statusText)"
    )
    let liveContext = PcCardLiveSessionContext(
        live: summary.live,
        showsLatency: diagnosis.showsLatency,
        lastCloseReason: summary.lastCloseReason,
        baseText: diagnosis.secondValue,
        baseTone: diagnosis.secondTone
    )
    return HomePcCardModel(
        id: summary.id,
        name: name,
        statusSummary: "\(name), \(diagnosis.statusText)",
        copyableText: summary.address.isEmpty ? name : summary.address,
        visual: visual,
        sessionLiveContext: liveContext,
        commandSpec: diagnosis.commandSpec,
        boundSlotNames: boundNames
    )
}

/// Live leaf text for a PC card's second fact row: injects 1 Hz RTT or retry
/// countdown from `HostLiveTelemetry` without invalidating the card itself.
func pcCardLiveSessionValue(
    connectionId: String,
    context: PcCardLiveSessionContext,
    telemetry: [String: HostLiveTelemetry],
    words: L10n = .app
) -> String {
    let live = telemetry[connectionId]
    if context.showsLatency, let ms = live?.latencyMs {
        return "\(context.baseText) · \(words.latencyMs(Int(ms.rounded())))"
    }
    if context.live == .connecting || context.live == .unstable, let retry = live?.retryInSeconds {
        return context.lastCloseReason == .kicked
            ? words.disconnectedOnThePc
            : words.retryingInNSlotsHeld(retry)
    }
    return context.baseText
}

/// Confirmation text for Forget PC naming every bound controller that will drop (D-71).
struct ForgetPcConfirmation: Equatable {
    let id: String
    let title: String
    let message: String
    let confirm: String
    let cancel: String
}

func forgetPcConfirmation(
    id: String,
    name: String,
    boundSlotNames: [String],
    words: L10n = .app
) -> ForgetPcConfirmation {
    let message = boundSlotNames.isEmpty
        ? words.forgetWarningBody
        : words.forgetPcWithBindingsBody(name, boundSlotNames.joined(separator: ", "))
    return ForgetPcConfirmation(
        id: id,
        title: words.forgetTitle(name),
        message: message,
        confirm: words.forget,
        cancel: words.cancel
    )
}

/// Status headline text for a PC summary without allocating a full card model
/// (used by Connections search pre-filtering before card mapping).
func pcCardStatusText(
    _ summary: ConnectionSummary,
    pairingInFlight: Bool = false,
    words: L10n = .app
) -> String {
    if summary.identityChanged {
        return words.securityIdentityChanged
    }
    if summary.pcBusy {
        return words.pcIsBusy
    }
    if summary.compat == .satelliteUpdateRequired || summary.compat == .dishUpdateRequired {
        return words.updateNeeded
    }
    if pairingInFlight {
        return words.pairingEllipsis
    }
    return linkStateStatusText(summary, words: words)
}

private func linkStateStatusText(_ summary: ConnectionSummary, words: L10n) -> String {
    switch summary.live {
    case .found: words.found
    case .stale: words.needsPairing
    case .saved: summary.lastCloseReason == .replaced ? words.sessionEndedTitle : words.offline
    case .ready: summary.lastCloseReason == .replaced ? words.sessionEndedTitle : words.ready
    case .connecting: summary.isRetrying ? words.connectionLost : words.connectingEllipsis
    case .unstable: words.stoppedResponding
    case .connected: summary.boundSlotIds.isEmpty ? words.online : words.streaming
    }
}

private struct PcCardDiagnosis {
    let statusText: String
    let statusTone: Color
    let action: PcTileVisual.ActionVisual?
    let secondLabel: String
    let secondValue: String
    let secondTone: Color
    let showsLatency: Bool
    let commandSpec: PcCardCommandSpec

    init(
        statusText: String,
        statusTone: Color,
        action: PcTileVisual.ActionVisual?,
        secondLabel: String,
        secondValue: String,
        secondTone: Color,
        showsLatency: Bool = false,
        commandSpec: PcCardCommandSpec
    ) {
        self.statusText = statusText
        self.statusTone = statusTone
        self.action = action
        self.secondLabel = secondLabel
        self.secondValue = secondValue
        self.secondTone = secondTone
        self.showsLatency = showsLatency
        self.commandSpec = commandSpec
    }
}

private func pcCardDiagnosis(
    _ summary: ConnectionSummary,
    pairingInFlight: Bool,
    isWaking: Bool,
    wakeStillWaiting: Bool,
    wakeFailed: Bool,
    words: L10n
) -> PcCardDiagnosis {
    if summary.identityChanged {
        return PcCardDiagnosis(
            statusText: words.securityIdentityChanged,
            statusTone: DishTheme.error,
            action: PcTileVisual.ActionVisual(title: words.pairAgain, prominent: false),
            secondLabel: words.session,
            secondValue: words.itsKeyNoLongerMatches,
            secondTone: DishTheme.muted,
            commandSpec: PcCardCommandSpec(primary: .pairAgain, canDisconnect: false, canForget: true)
        )
    }
    if summary.pcBusy {
        return PcCardDiagnosis(
            statusText: words.pcIsBusy,
            statusTone: DishTheme.warning,
            action: PcTileVisual.ActionVisual(title: words.tryAgain, prominent: true),
            secondLabel: words.session,
            secondValue: words.tryAgainInAMoment,
            secondTone: DishTheme.muted,
            commandSpec: PcCardCommandSpec(primary: .tryAgain, canDisconnect: false, canForget: false)
        )
    }
    if let compat = protocolCompatDiagnosis(summary, words: words) {
        return compat
    }
    if pairingInFlight {
        return PcCardDiagnosis(
            statusText: words.pairingEllipsis,
            statusTone: DishTheme.primary,
            action: PcTileVisual.ActionVisual(title: words.cancel, prominent: false),
            secondLabel: words.session,
            secondValue: words.confirmCodeOnThePc,
            secondTone: DishTheme.muted,
            commandSpec: PcCardCommandSpec(primary: .cancel, canDisconnect: false, canForget: false)
        )
    }
    return linkStateDiagnosis(summary, isWaking: isWaking, wakeStillWaiting: wakeStillWaiting, wakeFailed: wakeFailed, words: words)
}

private func protocolCompatDiagnosis(_ summary: ConnectionSummary, words: L10n) -> PcCardDiagnosis? {
    switch summary.compat {
    case .satelliteUpdateRequired:
        PcCardDiagnosis(
            statusText: words.updateNeeded,
            statusTone: DishTheme.warning,
            action: PcTileVisual.ActionVisual(title: words.howToUpdate, prominent: false),
            secondLabel: words.session,
            secondValue: words.needsSatelliteVOrLater("2.5"),
            secondTone: DishTheme.muted,
            commandSpec: PcCardCommandSpec(primary: .howToUpdate, canDisconnect: false, canForget: true)
        )
    case .dishUpdateRequired:
        PcCardDiagnosis(
            statusText: words.updateNeeded,
            statusTone: DishTheme.warning,
            action: PcTileVisual.ActionVisual(title: words.updateDish, prominent: true),
            secondLabel: words.session,
            secondValue: words.needsDishVOrLater("1.0"),
            secondTone: DishTheme.muted,
            commandSpec: PcCardCommandSpec(primary: .updateDish, canDisconnect: false, canForget: true)
        )
    case .current, .satelliteUpdateAvailable, .unknown:
        nil
    }
}

private func linkStateDiagnosis(
    _ summary: ConnectionSummary,
    isWaking: Bool,
    wakeStillWaiting: Bool,
    wakeFailed: Bool,
    words: L10n
) -> PcCardDiagnosis {
    switch summary.live {
    case .found:
        PcCardDiagnosis(
            statusText: words.found,
            statusTone: DishTheme.muted,
            action: PcTileVisual.ActionVisual(title: words.pair, prominent: true),
            secondLabel: words.session,
            secondValue: words.notPairedYet,
            secondTone: DishTheme.muted,
            commandSpec: PcCardCommandSpec(primary: .pair, canDisconnect: false, canForget: summary.record != .none)
        )
    case .stale:
        PcCardDiagnosis(
            statusText: words.needsPairing,
            statusTone: DishTheme.warning,
            action: PcTileVisual.ActionVisual(title: words.pairAgain, prominent: true),
            secondLabel: words.session,
            secondValue: words.thePcForgotThisDevice,
            secondTone: DishTheme.muted,
            commandSpec: PcCardCommandSpec(primary: .pairAgain, canDisconnect: false, canForget: true)
        )
    case .saved:
        savedLinkDiagnosis(summary, isWaking: isWaking, wakeStillWaiting: wakeStillWaiting, wakeFailed: wakeFailed, words: words)
    case .ready:
        readyLinkDiagnosis(summary, words: words)
    case .connecting:
        connectingLinkDiagnosis(summary, words: words)
    case .unstable:
        PcCardDiagnosis(
            statusText: words.stoppedResponding,
            statusTone: DishTheme.warning,
            action: PcTileVisual.ActionVisual(title: words.reconnect, prominent: false),
            secondLabel: words.session,
            secondValue: words.notResponding,
            secondTone: DishTheme.warning,
            commandSpec: PcCardCommandSpec(primary: .reconnect, canDisconnect: true, canForget: true)
        )
    case .connected:
        connectedLinkDiagnosis(summary, words: words)
    }
}

private func savedLinkDiagnosis(
    _ summary: ConnectionSummary,
    isWaking: Bool,
    wakeStillWaiting: Bool,
    wakeFailed: Bool,
    words: L10n
) -> PcCardDiagnosis {
    if summary.lastCloseReason == .replaced {
        return PcCardDiagnosis(
            statusText: words.sessionEndedTitle,
            statusTone: DishTheme.muted,
            action: PcTileVisual.ActionVisual(title: words.connect, prominent: false),
            secondLabel: words.session,
            secondValue: words.replacedByANewerSession,
            secondTone: DishTheme.muted,
            commandSpec: PcCardCommandSpec(primary: .connect, canDisconnect: false, canForget: true)
        )
    }
    if isWaking {
        return PcCardDiagnosis(
            statusText: words.wakingEllipsis,
            statusTone: DishTheme.primary,
            action: PcTileVisual.ActionVisual(title: words.cancel, prominent: false),
            secondLabel: words.session,
            secondValue: wakeStillWaiting ? words.stillWaitingForThePc : words.reachingThePc,
            secondTone: DishTheme.muted,
            commandSpec: PcCardCommandSpec(primary: .cancel, canDisconnect: false, canForget: true)
        )
    }
    if summary.macAddress != nil {
        return PcCardDiagnosis(
            statusText: wakeFailed ? words.didNotWake : words.offline,
            statusTone: wakeFailed ? DishTheme.warning : DishTheme.muted,
            action: PcTileVisual.ActionVisual(title: words.wakePc, prominent: true),
            secondLabel: words.session,
            secondValue: words.asleepOrOffTheNetwork,
            secondTone: DishTheme.muted,
            commandSpec: PcCardCommandSpec(primary: .wakePc, canDisconnect: false, canForget: true)
        )
    }
    return PcCardDiagnosis(
        statusText: words.offline,
        statusTone: DishTheme.muted,
        action: nil,
        secondLabel: words.session,
        secondValue: words.asleepOrOffTheNetwork,
        secondTone: DishTheme.muted,
        commandSpec: PcCardCommandSpec(primary: nil, canDisconnect: false, canForget: true)
    )
}

private func readyLinkDiagnosis(_ summary: ConnectionSummary, words: L10n) -> PcCardDiagnosis {
    if summary.lastCloseReason == .replaced {
        return PcCardDiagnosis(
            statusText: words.sessionEndedTitle,
            statusTone: DishTheme.muted,
            action: PcTileVisual.ActionVisual(title: words.connect, prominent: false),
            secondLabel: words.session,
            secondValue: words.replacedByANewerSession,
            secondTone: DishTheme.muted,
            commandSpec: PcCardCommandSpec(primary: .connect, canDisconnect: false, canForget: true)
        )
    }
    return PcCardDiagnosis(
        statusText: words.ready,
        statusTone: DishTheme.primary,
        action: PcTileVisual.ActionVisual(title: words.connect, prominent: true),
        secondLabel: words.session,
        secondValue: words.pairedNotConnected,
        secondTone: DishTheme.muted,
        commandSpec: PcCardCommandSpec(primary: .connect, canDisconnect: false, canForget: true)
    )
}

private func connectingLinkDiagnosis(_ summary: ConnectionSummary, words: L10n) -> PcCardDiagnosis {
    if summary.isRetrying {
        let detail = summary.lastCloseReason == .kicked ? words.disconnectedOnThePc : words.reachingThePc
        return PcCardDiagnosis(
            statusText: words.connectionLost,
            statusTone: DishTheme.warning,
            action: PcTileVisual.ActionVisual(title: words.reconnectNow, prominent: true),
            secondLabel: words.session,
            secondValue: detail,
            secondTone: DishTheme.muted,
            commandSpec: PcCardCommandSpec(primary: .reconnectNow, canDisconnect: true, canForget: true)
        )
    }
    return PcCardDiagnosis(
        statusText: words.connectingEllipsis,
        statusTone: DishTheme.primary,
        action: PcTileVisual.ActionVisual(title: words.cancel, prominent: false),
        secondLabel: words.session,
        secondValue: words.reachingThePc,
        secondTone: DishTheme.muted,
        commandSpec: PcCardCommandSpec(primary: .cancel, canDisconnect: false, canForget: true)
    )
}

private func connectedLinkDiagnosis(_ summary: ConnectionSummary, words: L10n) -> PcCardDiagnosis {
    let status = summary.boundSlotIds.isEmpty ? words.online : words.streaming
    if summary.backendUnavailable {
        return PcCardDiagnosis(
            statusText: status,
            statusTone: DishTheme.warning,
            action: nil,
            secondLabel: words.virtualControllers,
            secondValue: words.unavailableLabel,
            secondTone: DishTheme.warning,
            commandSpec: PcCardCommandSpec(primary: nil, canDisconnect: true, canForget: true)
        )
    }
    if summary.mouseControlDenyReason == ProtocolConstants.hostDenyDisabledByHost {
        return PcCardDiagnosis(
            statusText: status,
            statusTone: DishTheme.success,
            action: nil,
            secondLabel: words.pointerLabel,
            secondValue: words.mouseControlIsOff,
            secondTone: DishTheme.warning,
            commandSpec: PcCardCommandSpec(primary: nil, canDisconnect: true, canForget: true)
        )
    }
    if summary.mouseControlDenyReason == ProtocolConstants.hostDenyNotSupported {
        return PcCardDiagnosis(
            statusText: status,
            statusTone: DishTheme.success,
            action: nil,
            secondLabel: words.pointerLabel,
            secondValue: words.mouseControlNotSupported,
            secondTone: DishTheme.muted,
            commandSpec: PcCardCommandSpec(primary: nil, canDisconnect: true, canForget: true)
        )
    }
    return PcCardDiagnosis(
        statusText: status,
        statusTone: DishTheme.success,
        action: nil,
        secondLabel: words.session,
        secondValue: status,
        secondTone: DishTheme.onSurface,
        showsLatency: true,
        commandSpec: PcCardCommandSpec(primary: nil, canDisconnect: true, canForget: true)
    )
}
