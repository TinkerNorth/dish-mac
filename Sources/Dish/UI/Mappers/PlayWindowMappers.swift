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

/// Sound control intent inside the D-96 on-demand command overlay.
enum PlayOverlaySoundIntent: Equatable {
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

/// Pure 4-line state for the opt-in non-interactive 2 Hz Telemetry HUD (D-96).
struct PlayTelemetryHudState: Equatable {
    let lines: [String]
}

/// Pure visual state for the Telemetry On/Off toggle inside the command overlay.
struct PlayTelemetryToggleState: Equatable {
    let label: String
    let isOn: Bool
    let tint: Color?
}

func playTelemetryHudLeafState(
    enabled: Bool,
    telemetry: ScreenMediaTelemetry,
    words: L10n = .app
) -> PlayTelemetryHudState? {
    guard enabled else { return nil }
    return playTelemetryHudState(telemetry, words: words)
}

func playTelemetryToggleState(enabled: Bool, words: L10n = .app) -> PlayTelemetryToggleState {
    let suffix = enabled ? words.on : words.off
    return PlayTelemetryToggleState(
        label: "\(words.telemetry): \(suffix)",
        isOn: enabled,
        tint: enabled ? DishTheme.primary : nil
    )
}

/// Pure view model for the D-96 video-player-style Play window and on-demand command overlay.
struct PlayWindowState: Equatable {
    let connectionId: String?
    let windowTitle: String
    let overlayTitle: String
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
}

func playWindowState(
    facts: PlayWindowFacts,
    isFullScreen: Bool,
    words: L10n = .app
) -> PlayWindowState {
    let windowTitle = playWindowTitle(facts, words: words)
    let bannerDecision = ScreenDecisions.playPillStatus(
        isStarting: facts.isStarting,
        isStoppedResponding: facts.isStoppedResponding,
        isCaptureBlocked: facts.isCaptureBlocked,
        closingAppName: facts.closingAppName,
        stillRunningAppName: facts.stillRunningAppName,
        soundOff: facts.soundOffBannerActive,
        couldntPlaySound: facts.couldntPlaySound,
        hasFirstPicture: facts.hasFirstPicture
    )
    let closeConfirm = playWindowCloseConfirm(facts, words: words)
    let forceCloseConfirm = playWindowForceCloseConfirm(facts, words: words)
    return PlayWindowState(
        connectionId: facts.connectionId,
        windowTitle: windowTitle,
        overlayTitle: windowTitle,
        banner: mapStatusBanner(bannerDecision, canForceClose: forceCloseConfirm != nil, words: words),
        resumeTitle: words.resume,
        dismissHelp: words.close,
        leaveStreamTitle: words.leaveStream,
        leaveStreamHelp: words.leaveStreamDescription,
        telemetryTitle: words.telemetry,
        telemetryOnLabel: words.on,
        telemetryOffLabel: words.off,
        soundAction: playOverlaySoundAction(facts, words: words),
        fullScreenTitle: isFullScreen ? words.exitFullScreenAction : words.fullScreenAction,
        fullScreenSymbolName: isFullScreen
            ? "arrow.down.right.and.arrow.up.left"
            : "arrow.up.left.and.arrow.down.right",
        canCloseApp: closeConfirm != nil,
        closeAppTitle: words.closeApp,
        closeConfirm: closeConfirm,
        canForceClose: forceCloseConfirm != nil,
        forceCloseTitle: words.forceClose,
        forceCloseConfirm: forceCloseConfirm
    )
}

/// Pure 2 Hz D-96 Telemetry HUD mapper: up to 4 compact tabular-mono lines
/// (`resolution · fps`, `codec · strategy`, `latency · RTT · dec`, `bitrate · loss · sound`).
func playTelemetryHudState(_ telemetry: ScreenMediaTelemetry, words: L10n = .app) -> PlayTelemetryHudState {
    var lines: [String] = []
    if telemetry.width > 0, telemetry.height > 0 {
        lines.append(words.pictureFigures(telemetry.width, telemetry.height, telemetry.fps))
    }
    if let codecLine = telemetryCodecLine(telemetry, words: words) {
        lines.append(codecLine)
    }
    if let latencyLine = telemetryLatencyLine(telemetry, words: words) {
        lines.append(latencyLine)
    }
    lines.append(telemetryNetworkAudioLine(telemetry, words: words))
    return PlayTelemetryHudState(lines: lines)
}

private func telemetryCodecLine(_ telemetry: ScreenMediaTelemetry, words: L10n) -> String? {
    guard let codec = telemetry.codec else { return nil }
    let codecName = switch codec {
    case .h264: "H.264"
    case .hevc: "HEVC"
    }
    guard let strategy = telemetry.captureStrategy else { return codecName }
    let strategyLabel = strategy == .virtual ? words.captureVirtual : words.captureMirror
    return "\(codecName) · \(strategyLabel)"
}

private func telemetryLatencyLine(_ telemetry: ScreenMediaTelemetry, words: L10n) -> String? {
    var parts: [String] = []
    if let latencyMs = telemetry.latencyMs, latencyMs > 0 {
        parts.append(words.latencyMs(latencyMs))
    }
    if let rttMs = telemetry.rttMs {
        parts.append(words.telemetryRttMs(formatCompactMs(rttMs)))
    }
    if let decodeMs = telemetry.decodeMs {
        parts.append(words.telemetryDecodeMs(formatCompactMs(decodeMs)))
    }
    guard !parts.isEmpty else { return nil }
    return parts.joined(separator: " · ")
}

private func telemetryNetworkAudioLine(_ telemetry: ScreenMediaTelemetry, words: L10n) -> String {
    let mbps = Double(telemetry.bitsPerSecond) / 1_000_000.0
    let mbpsText = words.telemetryMbps(String(format: "%.1f", locale: Locale.current, mbps))
    let lossText = words.telemetryLossPercent(String(format: "%.1f", locale: Locale.current, telemetry.lossPercent))
    let audioText: String = switch telemetry.audioState {
    case .soundOn: words.soundOn
    case .soundOff: words.soundOff
    case .soundElsewhere: words.soundElsewhere
    case .noSound: words.noSound
    }
    return "\(mbpsText) · \(lossText) · \(audioText)"
}

private func formatCompactMs(_ ms: Double) -> String {
    if ms >= 10.0 || ms.rounded() == ms {
        return String(format: "%.0f", locale: Locale.current, ms.rounded())
    }
    return String(format: "%.1f", locale: Locale.current, ms)
}

private func playOverlaySoundAction(_ facts: PlayWindowFacts, words: L10n) -> PlayOverlaySoundAction {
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
