// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishEngine
import Foundation
import SwiftUI

struct PlayPillStatusVisual: Equatable {
    let text: String
    let tone: Color
    let mark: PlayStatusMarkVisual
}

struct PlayPillSoundItem: Equatable {
    let title: String
    let isEnabled: Bool
    let accessibilityHint: String
}

/// Pure view model for the D-94 dedicated Play window and floating Play pill.
struct PlayWindowState: Equatable {
    let connectionId: String?
    let windowTitle: String
    let pillTitle: String
    let pillStatus: PlayPillStatusVisual?
    let keepPillVisible: Bool
    let pictureFigures: String?
    let soundItem: PlayPillSoundItem?
    let fullScreenTitle: String
    let canCloseApp: Bool
    let closeAppTitle: String
    let stopTitle: String
    let closeConfirm: PcDetailCloseAppConfirmation?
}

func playWindowState(
    facts: PlayWindowFacts,
    isFullScreen: Bool,
    words: L10n = .app
) -> PlayWindowState {
    let windowTitle = playWindowTitle(facts, words: words)
    let pillTitle = facts.pcName.isEmpty ? words.play : facts.pcName
    let pillDecision = ScreenDecisions.playPillStatus(
        isStarting: facts.isStarting,
        isStoppedResponding: facts.isStoppedResponding,
        isCaptureBlocked: facts.isCaptureBlocked,
        closingAppName: facts.closingAppName,
        stillRunningAppName: facts.stillRunningAppName,
        soundOff: facts.audioRoute == .off,
        couldntPlaySound: facts.couldntPlaySound
    )
    let pillStatus = mapPillStatus(pillDecision, words: words)
    let closeConfirm = playWindowCloseConfirm(facts, words: words)
    return PlayWindowState(
        connectionId: facts.connectionId,
        windowTitle: windowTitle,
        pillTitle: pillTitle,
        pillStatus: pillStatus,
        keepPillVisible: pillStatus != nil || !facts.hasFirstPicture,
        pictureFigures: screenPictureFiguresText(facts.telemetry, words: words),
        soundItem: playPillSoundItem(facts, words: words),
        fullScreenTitle: isFullScreen ? words.exitFullScreenMenu : words.fullScreenMenu,
        canCloseApp: closeConfirm != nil,
        closeAppTitle: words.closeAppMenu,
        stopTitle: words.stopWord,
        closeConfirm: closeConfirm
    )
}

private func playPillSoundItem(_ facts: PlayWindowFacts, words: L10n) -> PlayPillSoundItem? {
    if !facts.hostSoundSupported {
        return PlayPillSoundItem(
            title: words.soundHereMenu,
            isEnabled: false,
            accessibilityHint: words.soundNotSupported
        )
    }
    guard facts.audioOn != .selfDevice else { return nil }
    let title = facts.audioRoute == .off ? words.soundWithTheScreenMenu : words.soundHereMenu
    return PlayPillSoundItem(title: title, isEnabled: true, accessibilityHint: "")
}

private func playWindowTitle(_ facts: PlayWindowFacts, words: L10n) -> String {
    let appTitle: String = if !facts.appName.isEmpty {
        facts.appName
    } else if facts.appId != nil, facts.isDesktop {
        words.desktopApp
    } else {
        ""
    }
    if !appTitle.isEmpty, !facts.pcName.isEmpty {
        return "\(appTitle) · \(facts.pcName)"
    }
    return facts.pcName.isEmpty ? words.play : facts.pcName
}

private func playWindowCloseConfirm(_ facts: PlayWindowFacts, words: L10n) -> PcDetailCloseAppConfirmation? {
    guard !facts.isDesktop, let appId = facts.appId, facts.closingAppName == nil else { return nil }
    return PcDetailCloseAppConfirmation(
        appId: appId,
        appName: facts.appName,
        title: words.closeAppTitle(facts.appName),
        message: paragraph(words.closeAppMessage, words.closeCurrentAppStopsPicture),
        confirm: words.closeApp,
        cancel: words.cancel
    )
}

private func mapPillStatus(_ status: PlayPillStatus, words: L10n) -> PlayPillStatusVisual? {
    switch status {
    case .none:
        nil
    case .starting:
        PlayPillStatusVisual(text: words.startingEllipsis, tone: DishTheme.muted, mark: .spinner)
    case .stoppedResponding:
        PlayPillStatusVisual(text: words.stoppedResponding, tone: DishTheme.warning, mark: .triangle(DishTheme.warning))
    case .screenNotAvailable:
        PlayPillStatusVisual(text: words.screenNotAvailable, tone: DishTheme.warning, mark: .triangle(DishTheme.warning))
    case .closing:
        PlayPillStatusVisual(text: words.closingEllipsis, tone: DishTheme.muted, mark: .spinner)
    case .stillRunning:
        PlayPillStatusVisual(text: words.stillRunning, tone: DishTheme.warning, mark: .triangle(DishTheme.warning))
    case .couldntPlaySound:
        PlayPillStatusVisual(text: words.couldntPlayTheSound, tone: DishTheme.warning, mark: .triangle(DishTheme.warning))
    case .soundOff:
        PlayPillStatusVisual(text: words.soundOff, tone: DishTheme.muted, mark: .ring(DishTheme.muted))
    }
}
