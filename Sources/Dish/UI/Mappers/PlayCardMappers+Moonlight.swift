// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishEngine
import Foundation
import SwiftUI

struct MappedPlayStatus {
    let text: String
    let tone: Color
    let mark: PlayStatusMarkVisual
    let pcFix: PcTileVisual.ActionVisual?
    let pcFixAction: PcCardCommandSpec.PrimaryAction?

    init(
        text: String,
        tone: Color,
        mark: PlayStatusMarkVisual,
        pcFix: PcTileVisual.ActionVisual? = nil,
        pcFixAction: PcCardCommandSpec.PrimaryAction? = nil
    ) {
        self.text = text
        self.tone = tone
        self.mark = mark
        self.pcFix = pcFix
        self.pcFixAction = pcFixAction
    }
}

struct PlayCardBuildOptions {
    let isPlayWindowOpen: Bool
    let pairingInFlight: Bool
    let isWaking: Bool
    var wakeStillWaiting = false
    let wakeFailed: Bool
    var selectedDestinationId: String?
}

/// Shared D-116 waking status for Satellite and Moonlight Play cards (`A36` / `A39`):
/// `Waking…` for the first 15 s, `Still waiting for the PC` thereafter, with tonal `Cancel`.
func wakingPlayStatus(stillWaiting: Bool, words: L10n) -> MappedPlayStatus {
    MappedPlayStatus(
        text: stillWaiting ? words.stillWaitingForThePc : words.wakingEllipsis,
        tone: DishTheme.primary,
        mark: .spinner,
        pcFix: PcTileVisual.ActionVisual(title: words.cancel, prominent: false),
        pcFixAction: .cancel
    )
}

func buildMoonlightPlayCard(
    summary: ConnectionSummary,
    apps: [MoonlightApp],
    options: PlayCardBuildOptions,
    words: L10n
) -> HomePlayCardModel {
    let name = connectionTitle(summary)
    let mapped = moonlightPlayStatus(summary: summary, options: options, words: words)
    let tiles = moonlightPlayTiles(summary: summary, name: name, apps: apps, isWaking: options.isWaking, words: words)
    let commandSpec = PlayCardCommandSpec(
        pcFix: mapped.pcFixAction,
        canShowHere: false,
        canSoundHere: false,
        canSoundWithScreen: false,
        canStop: options.isPlayWindowOpen
    )
    let stopButton = options.isPlayWindowOpen ? PlayStopButtonVisual(isEnabled: true, tooltip: words.stopWord) : nil
    let accessibleSummary = "\(words.play), \(name), \(mapped.text)"
    let visual = PlayCardVisual(
        pcName: name,
        address: summary.address,
        statusText: mapped.text,
        statusTone: mapped.tone,
        statusMark: mapped.mark,
        pcFix: mapped.pcFix,
        soundButton: nil,
        stopButton: stopButton,
        tiles: tiles,
        accessibilitySummary: accessibleSummary
    )
    return HomePlayCardModel(
        id: summary.id,
        name: name,
        statusSummary: accessibleSummary,
        copyableText: summary.address.isEmpty ? name : summary.address,
        visual: visual,
        commandSpec: commandSpec,
        soundHereIsOn: false,
        stopAlsoStopsSoundAlone: false,
        destinationAccessory: nil
    )
}

private func moonlightPlayTiles(
    summary: ConnectionSummary,
    name: String,
    apps: [MoonlightApp],
    isWaking: Bool,
    words: L10n
) -> [PlayAppTileVisual] {
    let screenApps = apps.map { app -> ScreenApp in
        let isDesktop = app.title.localizedCaseInsensitiveContains("desktop")
        return ScreenApp(
            id: app.id,
            kind: isDesktop ? .desktop : .game,
            name: app.title,
            hasArt: true,
            hdrSupported: app.hdrSupported
        )
    }
    let tilesEnabled = !isWaking && (summary.live != .saved || summary.macAddress != nil)
    return buildPlayAppTiles(
        pcName: name,
        state: nil,
        remembered: RememberedScreenGrant(granted: true, apps: screenApps),
        tilesEnabled: tilesEnabled,
        selectedAppId: nil,
        words: words
    )
}

private func moonlightPlayStatus(
    summary: ConnectionSummary,
    options: PlayCardBuildOptions,
    words: L10n
) -> MappedPlayStatus {
    if options.isPlayWindowOpen {
        return MappedPlayStatus(text: words.showingHere, tone: DishTheme.onSurface, mark: .dot(DishTheme.success))
    }
    if options.isWaking {
        return wakingPlayStatus(stillWaiting: options.wakeStillWaiting, words: words)
    }
    if summary.live == .saved {
        let pc = homePcCardModel(
            summary,
            slotsById: [:],
            pairingInFlight: options.pairingInFlight,
            isWaking: options.isWaking,
            wakeFailed: options.wakeFailed,
            words: words
        )
        return MappedPlayStatus(
            text: pc.visual.statusText,
            tone: pc.visual.statusTone,
            mark: options.wakeFailed ? .triangle(DishTheme.warning) : .ring(DishTheme.muted),
            pcFix: pc.visual.action,
            pcFixAction: pc.commandSpec.primary
        )
    }
    if summary.live == .connecting {
        return MappedPlayStatus(text: words.connecting, tone: DishTheme.primary, mark: .ring(DishTheme.primary))
    }
    return MappedPlayStatus(text: words.ready, tone: DishTheme.muted, mark: .ring(DishTheme.primary))
}
