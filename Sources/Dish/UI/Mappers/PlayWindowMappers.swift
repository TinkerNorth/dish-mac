// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishEngine
import Foundation
import SwiftUI

/// Transient non-blocking top-center status banner shown strictly for abnormal
/// or in-flight stream conditions (D-96). Nil at rest when live video is clean.
struct PlayStatusBannerVisual: Equatable {
    let text: String
    let tone: Color
    let mark: PlayStatusMarkVisual
    let forceCloseLabel: String?
    let dismissHelp: String?
}

/// D-96 top-bar muted/elsewhere sound badge shown inside `PlayCommandOverlayView.topBar`.
struct PlayTopBarSoundBadge: Equatable {
    let text: String
    let symbolName: String
}

/// Sound control intent inside the D-96 on-demand command overlay.
enum PlayOverlaySoundIntent: Equatable {
    case audioStream
    case mute
    case unmute
    case soundWithScreen
    case soundHere
    case unsupported
}

struct PlayOverlaySoundAction: Equatable {
    let title: String
    let symbolName: String
    let isEnabled: Bool
    let accessibilityHint: String
    let intent: PlayOverlaySoundIntent
}

/// Compact item in the D-99 in-overlay horizontal `Switch app` strip.
struct PlaySwitchAppItem: Equatable, Identifiable {
    let id: String
    let name: String
    let symbolName: String
    let isCurrent: Bool
    let tint: Color?
    let isRunning: Bool
    let isAllApps: Bool
}

/// Pure view model for the D-96/D-99/D-101/D-103 video-player Play window & command overlay.
struct PlayWindowState: Equatable {
    let connectionId: String?
    let appId: String?
    let windowTitle: String
    let overlayTitle: String
    let topBarSoundBadge: PlayTopBarSoundBadge?
    let banner: PlayStatusBannerVisual?
    let resumeTitle: String
    let dismissHelp: String
    let leaveStreamTitle: String
    let leaveStreamHelp: String
    let telemetryTitle: String
    let telemetryOnLabel: String
    let telemetryOffLabel: String
    let soundAction: PlayOverlaySoundAction
    let fullScreenTitle: String
    let fullScreenSymbolName: String
    let canCloseApp: Bool
    let closeAppTitle: String
    let closeConfirm: PcDetailCloseAppConfirmation?
    let canForceClose: Bool
    let forceCloseTitle: String
    let forceCloseConfirm: PcDetailCloseAppConfirmation?
    let sessionMode: ScreenSessionMode
    let inputModeLabel: String
    let inputModeSymbolName: String
    let showsPointerLockAction: Bool
    let pointerLockTitle: String
    let pointerLockedHint: String?
    var specialKeysTitle = ""
    var winCmdTitle = ""
    var altTabTitle = ""
    var ctrlAltDelTitle = ""
    var escTitle = ""
    var clipboardTitle = ""
    var sendClipboardTitle = ""
    var clipboardSyncLabel = ""
    let clipboardSyncEnabled: Bool
    var quickSettingsTitle = ""
    let quickSettings: StreamQuickSettingsVisual
    let audioStream: PlayAudioStreamVisual
    var savedForGameToast = ""
    var savedForPcToast = ""
    let switchApps: [PlaySwitchAppItem]
    let isMoonlight: Bool
    let congestionHint: String?
    var congestionSymbolName = "wifi.exclamationmark"
    let lowerBitrateTitle: String?
}

private struct PlayOverlayDynamicState {
    let windowTitle: String
    let bannerDecision: PlayPillStatus
    let closeConfirm: PcDetailCloseAppConfirmation?
    let forceCloseConfirm: PcDetailCloseAppConfirmation?
    let isFullScreen: Bool
    let pointerLocked: Bool
}

func playWindowState(
    facts: PlayWindowFacts,
    isFullScreen: Bool,
    pointerLocked: Bool = false,
    words: L10n = .app
) -> PlayWindowState {
    let dynamic = PlayOverlayDynamicState(
        windowTitle: playWindowTitle(facts, words: words),
        bannerDecision: playWindowBannerDecision(facts),
        closeConfirm: playWindowCloseConfirm(facts, words: words),
        forceCloseConfirm: playWindowForceCloseConfirm(facts, words: words),
        isFullScreen: isFullScreen,
        pointerLocked: pointerLocked
    )
    return assemblePlayWindowState(facts: facts, dynamic: dynamic, words: words)
}

private func assemblePlayWindowState(
    facts: PlayWindowFacts,
    dynamic: PlayOverlayDynamicState,
    words: L10n
) -> PlayWindowState {
    let modeWord = facts.sessionMode == .desktop ? words.desktopMode : words.gameMode
    let congested = facts.telemetry.lossPercent > 5.0
    let fsIcon = dynamic.isFullScreen ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right"
    var state = PlayWindowState(
        connectionId: facts.connectionId,
        appId: facts.appId,
        windowTitle: dynamic.windowTitle,
        overlayTitle: dynamic.windowTitle,
        topBarSoundBadge: playTopBarSoundBadge(facts, words: words),
        banner: mapStatusBanner(dynamic.bannerDecision, canForceClose: dynamic.forceCloseConfirm != nil, words: words),
        resumeTitle: words.resume,
        dismissHelp: words.close,
        leaveStreamTitle: words.leaveStream,
        leaveStreamHelp: words.leaveStreamDescription,
        telemetryTitle: words.telemetry,
        telemetryOnLabel: words.on,
        telemetryOffLabel: words.off,
        soundAction: playOverlaySoundAction(facts, words: words),
        fullScreenTitle: dynamic.isFullScreen ? words.exitFullScreenAction : words.fullScreenAction,
        fullScreenSymbolName: fsIcon,
        canCloseApp: dynamic.closeConfirm != nil && dynamic.forceCloseConfirm == nil,
        closeAppTitle: words.closeApp,
        closeConfirm: dynamic.closeConfirm,
        canForceClose: dynamic.forceCloseConfirm != nil,
        forceCloseTitle: words.forceClose,
        forceCloseConfirm: dynamic.forceCloseConfirm,
        sessionMode: facts.sessionMode,
        inputModeLabel: words.inputModeLabel(modeWord),
        inputModeSymbolName: facts.sessionMode == .desktop ? "cursorarrow" : "gamecontroller",
        showsPointerLockAction: facts.sessionMode == .game,
        pointerLockTitle: dynamic.pointerLocked ? words.releasePointerAction : words.captureInputAction,
        pointerLockedHint: dynamic.pointerLocked ? words.pointerCapturedHint : nil,
        clipboardSyncEnabled: facts.clipboardSyncEnabled,
        quickSettings: livePlayQuickSettingsVisual(facts, words: words),
        audioStream: playAudioStreamVisual(facts: facts, words: words),
        switchApps: buildSwitchAppItems(facts, words: words),
        isMoonlight: facts.isMoonlight,
        congestionHint: congested ? words.congestionDetectedHint : nil,
        lowerBitrateTitle: congested ? words.lowerBitrateAction : nil
    )
    applyPlayOverlayLabels(&state, words: words)
    return state
}

private func livePlayQuickSettingsVisual(_ facts: PlayWindowFacts, words: L10n) -> StreamQuickSettingsVisual {
    streamQuickSettingsVisual(
        facts.quickSettings,
        displayMetrics: facts.displayMetrics,
        gate: facts.hostCapabilities,
        liveHelperCode: facts.liveReconfigureHelperNote,
        isLiveSession: true,
        canSaveForGame: !facts.isDesktop && facts.appId != nil,
        words: words
    )
}

private func applyPlayOverlayLabels(_ state: inout PlayWindowState, words: L10n) {
    state.specialKeysTitle = words.specialKeys
    state.winCmdTitle = words.winCmdKey
    state.altTabTitle = words.altTabKey
    state.ctrlAltDelTitle = words.ctrlAltDelKey
    state.escTitle = words.escKey
    state.clipboardTitle = words.clipboardLabel
    state.sendClipboardTitle = words.sendClipboard
    state.clipboardSyncLabel = words.clipboardSyncLabel
    state.quickSettingsTitle = words.quickSettings
    state.savedForGameToast = words.savedForThisGameToast
    state.savedForPcToast = words.savedForThisPcToast
}

/// D-96 top-bar sound badge: shown whenever sound is muted (`Sound off`) or playing elsewhere.
private func playTopBarSoundBadge(_ facts: PlayWindowFacts, words: L10n) -> PlayTopBarSoundBadge? {
    guard facts.hostSoundSupported else { return nil }
    if facts.audioRoute == .off {
        return PlayTopBarSoundBadge(text: words.soundOff, symbolName: "speaker.slash.fill")
    }
    if facts.audioStream.locallyMuted {
        return PlayTopBarSoundBadge(text: words.audioStreamMutedLocally, symbolName: "speaker.slash.fill")
    }
    if facts.audioOn != .selfDevice, facts.audioOn != .none {
        return PlayTopBarSoundBadge(text: words.soundElsewhere, symbolName: "speaker.wave.2")
    }
    return nil
}

private func buildSwitchAppItems(_ facts: PlayWindowFacts, words: L10n) -> [PlaySwitchAppItem] {
    guard facts.connectionId != nil else { return [] }
    let apps = facts.switchableApps
    guard !apps.isEmpty else { return [] }
    let visible = Array(apps.prefix(5))
    var items = visible.map { app -> PlaySwitchAppItem in
        let name = app.kind == .desktop && app.name.isEmpty ? words.desktopApp : app.name
        let isCurrent = app.id == facts.appId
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
    items.append(PlaySwitchAppItem(
        id: "__all_apps__",
        name: words.allApps,
        symbolName: "square.grid.2x2",
        isCurrent: false,
        tint: nil,
        isRunning: false,
        isAllApps: true
    ))
    return items
}

private func playWindowBannerDecision(_ facts: PlayWindowFacts) -> PlayPillStatus {
    ScreenDecisions.playPillStatus(
        isStarting: facts.isStarting,
        isStoppedResponding: facts.isStoppedResponding,
        isCaptureBlocked: facts.isCaptureBlocked,
        closingAppName: facts.closingAppName,
        stillRunningAppName: facts.stillRunningAppName,
        soundOff: facts.soundOffBannerActive,
        couldntPlaySound: facts.couldntPlaySound,
        hasFirstPicture: facts.hasFirstPicture,
        liveReconfigureState: facts.liveReconfigureState
    )
}

private func playOverlaySoundAction(_ facts: PlayWindowFacts, words: L10n) -> PlayOverlaySoundAction {
    if !facts.isMoonlight {
        let isSilent = !facts.hostSoundSupported || facts.audioRoute == .off || facts.audioStream.locallyMuted
        let symbol = isSilent ? "speaker.slash.fill" : (facts.audioOn == .selfDevice ? "speaker.wave.2.fill" : "speaker.wave.2")
        return PlayOverlaySoundAction(
            title: words.audioStreamAction,
            symbolName: symbol,
            isEnabled: true,
            accessibilityHint: words.audioStreamAction,
            intent: .audioStream
        )
    }
    return playMoonlightSoundAction(facts, words: words)
}

private func playMoonlightSoundAction(_ facts: PlayWindowFacts, words: L10n) -> PlayOverlaySoundAction {
    if !facts.hostSoundSupported {
        return PlayOverlaySoundAction(
            title: words.soundNotSupported,
            symbolName: "speaker.slash",
            isEnabled: false,
            accessibilityHint: words.soundNotSupported,
            intent: .unsupported
        )
    }
    if facts.audioRoute == .off {
        return PlayOverlaySoundAction(
            title: words.soundWithTheScreen,
            symbolName: "speaker.slash.fill",
            isEnabled: true,
            accessibilityHint: words.unmuteAction,
            intent: .soundWithScreen
        )
    }
    if facts.audioOn == .selfDevice {
        return PlayOverlaySoundAction(
            title: words.muteAction,
            symbolName: "speaker.wave.2.fill",
            isEnabled: true,
            accessibilityHint: words.muteAction,
            intent: .mute
        )
    }
    return PlayOverlaySoundAction(
        title: words.soundHere,
        symbolName: "speaker.wave.2",
        isEnabled: true,
        accessibilityHint: words.soundHere,
        intent: .soundHere
    )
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

private func playWindowForceCloseConfirm(_ facts: PlayWindowFacts, words: L10n) -> PcDetailCloseAppConfirmation? {
    guard !facts.isDesktop,
          let appId = facts.stillRunningAppId,
          let appName = facts.stillRunningAppName,
          !appName.isEmpty else
    {
        return nil
    }
    return PcDetailCloseAppConfirmation(
        appId: appId,
        appName: appName,
        title: words.forceCloseAppTitle(appName),
        message: words.forceCloseAppMessage(appName),
        confirm: words.forceClose,
        cancel: words.cancel
    )
}

private func plainBanner(_ text: String, tone: Color, mark: PlayStatusMarkVisual) -> PlayStatusBannerVisual {
    PlayStatusBannerVisual(text: text, tone: tone, mark: mark, forceCloseLabel: nil, dismissHelp: nil)
}

private func mapStatusBanner(_ status: PlayPillStatus, canForceClose: Bool, words: L10n) -> PlayStatusBannerVisual? {
    switch status {
    case .none:
        nil
    case .starting:
        plainBanner(words.startingEllipsis, tone: DishTheme.muted, mark: .spinner)
    case .applying:
        plainBanner(words.applyingEllipsis, tone: DishTheme.muted, mark: .spinner)
    case .switching:
        plainBanner(words.switchingEllipsis, tone: DishTheme.muted, mark: .spinner)
    case .stoppedResponding:
        plainBanner(words.stoppedResponding, tone: DishTheme.warning, mark: .triangle(DishTheme.warning))
    case .screenNotAvailable:
        plainBanner(words.screenNotAvailable, tone: DishTheme.warning, mark: .triangle(DishTheme.warning))
    case .closing:
        plainBanner(words.closingEllipsis, tone: DishTheme.muted, mark: .spinner)
    case let .stillRunning(appName):
        PlayStatusBannerVisual(
            text: words.appIsStillRunning(appName),
            tone: DishTheme.warning,
            mark: .triangle(DishTheme.warning),
            forceCloseLabel: canForceClose ? words.forceClose : nil,
            dismissHelp: words.close
        )
    case .couldntPlaySound:
        plainBanner(words.couldntPlayTheSound, tone: DishTheme.muted, mark: .triangle(DishTheme.muted))
    case .soundOff:
        plainBanner(words.soundOff, tone: DishTheme.muted, mark: .ring(DishTheme.muted))
    }
}
