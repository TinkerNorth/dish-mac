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

/// Pure view model for the D-94 dedicated Play window and floating Play pill.
struct PlayWindowState: Equatable {
    let connectionId: String?
    let windowTitle: String
    let pillTitle: String
    let pillStatus: PlayPillStatusVisual?
    let keepPillVisible: Bool
    let pictureFigures: String?
    let showsSoundHere: Bool
    let soundHereTitle: String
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
    let title = playWindowTitle(facts, words: words)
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
        windowTitle: title,
        pillTitle: title,
        pillStatus: pillStatus,
        keepPillVisible: pillStatus != nil || !facts.hasFirstPicture,
        pictureFigures: screenPictureFiguresText(facts.telemetry, words: words),
        showsSoundHere: facts.hostSoundSupported && facts.audioOn != .selfDevice,
        soundHereTitle: words.soundHereMenu,
        fullScreenTitle: isFullScreen ? words.exitFullScreenMenu : words.fullScreenMenu,
        canCloseApp: closeConfirm != nil,
        closeAppTitle: words.closeAppMenu,
        stopTitle: words.stopWord,
        closeConfirm: closeConfirm
    )
}

private func playWindowTitle(_ facts: PlayWindowFacts, words: L10n) -> String {
    if !facts.isDesktop, !facts.appName.isEmpty, !facts.pcName.isEmpty {
        return "\(facts.appName) · \(facts.pcName)"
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
        confirm: words.close,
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
