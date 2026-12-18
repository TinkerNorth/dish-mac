// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishEngine
import Foundation
import SwiftUI

/// Pure model for one 340 pt Mac PC card (P1–P29, mac.md) driving both
/// visual rendering and D-49/D-50/D-52 commands from one source of truth.
struct HomePcCardModel: Identifiable, Equatable {
    let id: String
    let name: String
    let statusSummary: String
    let copyableText: String
    let visual: PcTileVisual
    let commandSpec: PcCardCommandSpec
    let boundSlotNames: [String]
}

/// Builds a PC card model (P1–P29) from a `ConnectionSummary` and active pairing state.
func homePcCardModel(
    _ summary: ConnectionSummary,
    slots: [ControllerSlot],
    pairingInFlight: Bool = false,
    words: L10n = .app
) -> HomePcCardModel {
    let name = connectionTitle(summary)
    let isMoonlight = summary.kind == .moonlight
    let kindLabel = isMoonlight ? words.moonlightHost : words.satellite
    let diagnosis = pcCardDiagnosis(summary, pairingInFlight: pairingInFlight, words: words)
    let boundNames = boundControllerNames(for: summary, slots: slots)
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
    return HomePcCardModel(
        id: summary.id,
        name: name,
        statusSummary: "\(name), \(diagnosis.statusText)",
        copyableText: summary.address.isEmpty ? name : summary.address,
        visual: visual,
        commandSpec: diagnosis.commandSpec,
        boundSlotNames: boundNames
    )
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

private struct PcCardDiagnosis {
    let statusText: String
    let statusTone: Color
    let action: PcTileVisual.ActionVisual?
    let secondLabel: String
    let secondValue: String
    let secondTone: Color
    let commandSpec: PcCardCommandSpec
}

private func pcCardDiagnosis(_ summary: ConnectionSummary, pairingInFlight: Bool, words: L10n) -> PcCardDiagnosis {
    if summary.identityChanged {
        return PcCardDiagnosis(
            statusText: words.securityIdentityChanged,
            statusTone: DishTheme.error,
            action: PcTileVisual.ActionVisual(title: words.pairAgain, prominent: false),
            secondLabel: words.session,
            secondValue: words.itsKeyNoLongerMatches,
            secondTone: DishTheme.muted,
            commandSpec: PcCardCommandSpec(primary: .pairAgain, canDisconnect: false, isPaired: true)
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
            commandSpec: PcCardCommandSpec(primary: .tryAgain, canDisconnect: false, isPaired: false)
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
            commandSpec: PcCardCommandSpec(primary: .cancel, canDisconnect: false, isPaired: false)
        )
    }
    return linkStateDiagnosis(summary, words: words)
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
            commandSpec: PcCardCommandSpec(primary: .howToUpdate, canDisconnect: false, isPaired: true)
        )
    case .dishUpdateRequired:
        PcCardDiagnosis(
            statusText: words.updateNeeded,
            statusTone: DishTheme.warning,
            action: PcTileVisual.ActionVisual(title: words.updateDish, prominent: true),
            secondLabel: words.session,
            secondValue: words.needsDishVOrLater("1.0"),
            secondTone: DishTheme.muted,
            commandSpec: PcCardCommandSpec(primary: .updateDish, canDisconnect: false, isPaired: true)
        )
    case .current, .satelliteUpdateAvailable, .unknown:
        nil
    }
}

private func linkStateDiagnosis(_ summary: ConnectionSummary, words: L10n) -> PcCardDiagnosis {
    switch summary.live {
    case .found:
        PcCardDiagnosis(
            statusText: words.found,
            statusTone: DishTheme.muted,
            action: PcTileVisual.ActionVisual(title: words.pair, prominent: true),
            secondLabel: words.session,
            secondValue: words.notPairedYet,
            secondTone: DishTheme.muted,
            commandSpec: PcCardCommandSpec(primary: .pair, canDisconnect: false, isPaired: false)
        )
    case .stale:
        PcCardDiagnosis(
            statusText: words.needsPairing,
            statusTone: DishTheme.warning,
            action: PcTileVisual.ActionVisual(title: words.pairAgain, prominent: true),
            secondLabel: words.session,
            secondValue: words.thePcForgotThisDevice,
            secondTone: DishTheme.muted,
            commandSpec: PcCardCommandSpec(primary: .pairAgain, canDisconnect: false, isPaired: true)
        )
    case .saved:
        savedLinkDiagnosis(summary, words: words)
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
            commandSpec: PcCardCommandSpec(primary: .reconnect, canDisconnect: true, isPaired: true)
        )
    case .connected:
        connectedLinkDiagnosis(summary, words: words)
    }
}

private func savedLinkDiagnosis(_ summary: ConnectionSummary, words: L10n) -> PcCardDiagnosis {
    if summary.lastCloseReason == .replaced {
        return PcCardDiagnosis(
            statusText: words.sessionEndedTitle,
            statusTone: DishTheme.muted,
            action: PcTileVisual.ActionVisual(title: words.connect, prominent: false),
            secondLabel: words.session,
            secondValue: words.replacedByANewerSession,
            secondTone: DishTheme.muted,
            commandSpec: PcCardCommandSpec(primary: .connect, canDisconnect: false, isPaired: true)
        )
    }
    return PcCardDiagnosis(
        statusText: words.offline,
        statusTone: DishTheme.muted,
        action: nil,
        secondLabel: words.session,
        secondValue: words.asleepOrOffTheNetwork,
        secondTone: DishTheme.muted,
        commandSpec: PcCardCommandSpec(primary: nil, canDisconnect: false, isPaired: true)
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
            commandSpec: PcCardCommandSpec(primary: .connect, canDisconnect: false, isPaired: true)
        )
    }
    return PcCardDiagnosis(
        statusText: words.ready,
        statusTone: DishTheme.primary,
        action: PcTileVisual.ActionVisual(title: words.connect, prominent: true),
        secondLabel: words.session,
        secondValue: words.pairedNotConnected,
        secondTone: DishTheme.muted,
        commandSpec: PcCardCommandSpec(primary: .connect, canDisconnect: false, isPaired: true)
    )
}

private func connectingLinkDiagnosis(_ summary: ConnectionSummary, words: L10n) -> PcCardDiagnosis {
    if let retry = summary.retryInSeconds {
        let detail = summary.lastCloseReason == .kicked
            ? words.disconnectedOnThePc
            : words.retryingInNSlotsHeld(retry)
        return PcCardDiagnosis(
            statusText: words.connectionLost,
            statusTone: DishTheme.warning,
            action: PcTileVisual.ActionVisual(title: words.reconnectNow, prominent: true),
            secondLabel: words.session,
            secondValue: detail,
            secondTone: DishTheme.muted,
            commandSpec: PcCardCommandSpec(primary: .reconnectNow, canDisconnect: true, isPaired: true)
        )
    }
    return PcCardDiagnosis(
        statusText: words.connectingEllipsis,
        statusTone: DishTheme.primary,
        action: PcTileVisual.ActionVisual(title: words.cancel, prominent: false),
        secondLabel: words.session,
        secondValue: words.reachingThePc,
        secondTone: DishTheme.muted,
        commandSpec: PcCardCommandSpec(primary: .cancel, canDisconnect: false, isPaired: true)
    )
}

private func connectedLinkDiagnosis(_ summary: ConnectionSummary, words: L10n) -> PcCardDiagnosis {
    let latency = summary.latencyMs.map { words.latencyMs(Int($0.rounded())) }
    let status = summary.boundSlotIds.isEmpty ? words.online : words.streaming
    let sessionParts = [status, latency].compactMap(\.self).joined(separator: " · ")
    if summary.mouseControlDenyReason == ProtocolConstants.hostDenyDisabledByHost {
        return PcCardDiagnosis(
            statusText: status,
            statusTone: DishTheme.success,
            action: nil,
            secondLabel: words.pointerLabel,
            secondValue: words.mouseControlIsOff,
            secondTone: DishTheme.warning,
            commandSpec: PcCardCommandSpec(primary: nil, canDisconnect: true, isPaired: true)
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
            commandSpec: PcCardCommandSpec(primary: nil, canDisconnect: true, isPaired: true)
        )
    }
    return PcCardDiagnosis(
        statusText: status,
        statusTone: DishTheme.success,
        action: nil,
        secondLabel: words.session,
        secondValue: sessionParts,
        secondTone: DishTheme.onSurface,
        commandSpec: PcCardCommandSpec(primary: nil, canDisconnect: true, isPaired: true)
    )
}

private func pcSlotsLine(_ summary: ConnectionSummary, words: L10n) -> (value: String, tone: Color) {
    let capacity = max(1, summary.maxControllers)
    let yours = summary.boundSlotIds.count
    let elsewhere = max(0, summary.otherSlots)
    let total = min(capacity, yours + elsewhere)
    let full = total >= capacity
    let tone = full ? DishTheme.warning : (total > 0 ? DishTheme.onSurface : DishTheme.muted)
    if yours > 0, elsewhere > 0 {
        return (words.nOfNNYoursNElsewhere(total, capacity, yours, elsewhere), tone)
    }
    if elsewhere > 0 {
        return (words.nOfNNElsewhere(total, capacity, elsewhere), tone)
    }
    if yours > 0 {
        return (words.nOfNNYours(total, capacity, yours), tone)
    }
    return (words.nOfN(total, capacity), tone)
}

private func boundControllerNames(for summary: ConnectionSummary, slots: [ControllerSlot]) -> [String] {
    let byId = Dictionary(uniqueKeysWithValues: slots.map { ($0.id, $0.name) })
    return summary.boundSlotIds.map { byId[$0] ?? padName(fromSlotId: $0) }
}
