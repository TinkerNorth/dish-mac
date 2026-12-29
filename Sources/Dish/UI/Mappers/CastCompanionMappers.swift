// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishEngine
import SwiftUI

/// Audio routing toggle for an active Chromecast stream (TV speakers vs This Mac).
enum CastCompanionAudioChoice: String, Equatable, Hashable, CaseIterable, Identifiable {
    case tvSpeakers
    case thisMac

    var id: String {
        rawValue
    }
}

/// Pure view model for the non-sheet Chromecast live companion remote popover (D-109).
struct CastCompanionVisual: Equatable {
    let title: String
    let appName: String
    let pullHereTitle: String
    let audioLabel: String
    let audioChoice: CastCompanionAudioChoice
    let audioOptions: [StreamPickerOption<CastCompanionAudioChoice>]
    let boundControllersText: String?
    let telemetryLabel: String
    let overlayMode: ScreenCastOverlayMode
    let overlayOptions: [StreamPickerOption<ScreenCastOverlayMode>]
    let switchApps: [PlaySwitchAppItem]
    let stopTvStreamTitle: String
    let closeAppTitle: String?
}

func castCompanionVisual(
    targetName: String,
    snapshot: PcScreenSnapshot,
    boundControllerCount: Int,
    words: L10n = .app
) -> CastCompanionVisual {
    let currentId = snapshot.state?.app?.id
    let matchedApp = currentId.flatMap { id in snapshot.state?.apps.first { $0.id == id } }
    let appTitle: String = if let matchedApp, !matchedApp.name.isEmpty {
        matchedApp.name
    } else if let currentId, !currentId.isEmpty, currentId != "desktop" {
        currentId
    } else {
        words.desktopApp
    }
    let audioOnSelf = snapshot.state?.audio.on == .selfDevice
    let switchApps = buildCastSwitchApps(snapshot: snapshot, words: words)
    let canClose = currentId != nil && matchedApp?.kind != .desktop && currentId != "desktop"
    return CastCompanionVisual(
        title: words.castCompanionTitle(targetName),
        appName: appTitle,
        pullHereTitle: words.pullHereAction,
        audioLabel: words.soundLabel,
        audioChoice: audioOnSelf ? .thisMac : .tvSpeakers,
        audioOptions: [
            StreamPickerOption(value: .tvSpeakers, label: words.castTvSpeakers),
            StreamPickerOption(value: .thisMac, label: words.soundHere)
        ],
        boundControllersText: boundControllerCount > 0 ? words.castBoundControllers(boundControllerCount) : nil,
        telemetryLabel: words.castTvTelemetryLabel,
        overlayMode: snapshot.castOverlayMode,
        overlayOptions: [
            StreamPickerOption(value: .off, label: words.off),
            StreamPickerOption(value: .intro, label: words.castOverlayIntro),
            StreamPickerOption(value: .pinned, label: words.castOverlayAlways)
        ],
        switchApps: switchApps,
        stopTvStreamTitle: words.castStopTvStream,
        closeAppTitle: canClose ? words.closeApp : nil
    )
}

private func buildCastSwitchApps(snapshot: PcScreenSnapshot, words: L10n) -> [PlaySwitchAppItem] {
    guard let apps = snapshot.state?.apps, !apps.isEmpty else { return [] }
    let currentId = snapshot.state?.app?.id
    return Array(apps.prefix(5)).map { app in
        let name = app.kind == .desktop && app.name.isEmpty ? words.desktopApp : app.name
        let isCurrent = app.id == currentId
        return PlaySwitchAppItem(
            id: app.id,
            name: name,
            symbolName: playAppSymbolName(app.kind),
            isCurrent: isCurrent,
            tint: isCurrent ? DishTheme.primary : nil,
            isRunning: app.running && app.kind != .desktop,
            isAllApps: false
        )
    }
}
