// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishEngine
import Foundation
import SwiftUI

enum PlayAudioStreamRouteChoice: String, Equatable, Hashable, CaseIterable, Identifiable {
    case withScreen
    case off

    var id: String {
        rawValue
    }
}

enum PlayAudioLocalMuteChoice: String, Equatable, Hashable, CaseIterable, Identifiable {
    case active
    case mutedLocally

    var id: String {
        rawValue
    }
}

struct PlayAudioStreamFactRow: Equatable, Identifiable {
    let id: String
    let label: String
    let value: String
    let tone: Color
}

/// Pure view model for the Satellite Play Command Overlay "Audio stream" popover.
struct PlayAudioStreamVisual: Equatable {
    let title: String
    let liveStateHeader: String
    let hostSupportsSound: Bool
    let receivingSound: Bool
    let routeLabel: String
    let routeHelp: String
    let routeChoice: PlayAudioStreamRouteChoice
    let routeOptions: [StreamPickerOption<PlayAudioStreamRouteChoice>]
    let localLabel: String
    let localHelp: String
    let localMuteChoice: PlayAudioLocalMuteChoice
    let localOptions: [StreamPickerOption<PlayAudioLocalMuteChoice>]
    let formatLabel: String
    let formatHelp: String
    let formatOptions: [StreamPickerOption<StreamSoundFormatPreference>]
    let captureLabel: String
    let captureHelp: String
    let captureLockedNote: String?
    let captureDisabled: Bool
    let captureOptions: [StreamPickerOption<StreamSoundStrategyPreference>]
    let scopeLabel: String
    let saveForGameLabel: String?
    let saveForPcLabel: String
    let resetLabel: String
    let hasCustomAudioSettings: Bool
    let settings: StreamQuickSettings
}

func playAudioStreamVisual(facts: PlayWindowFacts, words: L10n = .app) -> PlayAudioStreamVisual {
    let routeChoice: PlayAudioStreamRouteChoice = facts.audioRoute == .off ? .off : .withScreen
    let localChoice: PlayAudioLocalMuteChoice = facts.audioStream.locallyMuted ? .mutedLocally : .active
    let quick = facts.quickSettings
    let audioFormats = StreamSoundFormatPreference.allCases.filter {
        facts.hostCapabilities.supports(soundFormat: $0) || $0 == quick.soundFormat
    }
    return PlayAudioStreamVisual(
        title: words.audioStreamAction,
        liveStateHeader: words.audioStreamLiveState,
        hostSupportsSound: facts.hostSoundSupported,
        receivingSound: facts.audioStream.receivingSound,
        routeLabel: words.audioStreamRouteLabel,
        routeHelp: words.audioStreamRouteHelp,
        routeChoice: routeChoice,
        routeOptions: [
            StreamPickerOption(value: .withScreen, label: words.withTheScreen),
            StreamPickerOption(value: .off, label: words.off)
        ],
        localLabel: words.audioStreamLocalLabel,
        localHelp: words.audioStreamLocalHelp,
        localMuteChoice: localChoice,
        localOptions: [
            StreamPickerOption(value: .active, label: words.audioStreamLocalActive),
            StreamPickerOption(value: .mutedLocally, label: words.audioStreamLocalMuted)
        ],
        formatLabel: words.audioFormatLabel,
        formatHelp: words.audioStreamFormatHelp,
        formatOptions: audioFormats.map { StreamPickerOption(value: $0, label: streamSoundFormatLabel($0, words: words)) },
        captureLabel: words.audioStreamCaptureSectionLabel,
        captureHelp: soundStrategyHelpText(quick.soundStrategy, words: words),
        captureLockedNote: facts.audioStream.strategyLockedByHost ? words.audioStreamCaptureLocked : nil,
        captureDisabled: !facts.hostSoundSupported || facts.audioStream.strategyLockedByHost,
        captureOptions: StreamSoundStrategyPreference.allCases.map {
            StreamPickerOption(value: $0, label: streamSoundStrategyLabel($0, words: words))
        },
        scopeLabel: words.thisSessionScope,
        saveForGameLabel: !facts.isDesktop && facts.appId != nil ? words.saveForThisGame : nil,
        saveForPcLabel: words.saveForThisPc,
        resetLabel: words.resetToDefault,
        hasCustomAudioSettings: quick.soundFormat != .auto || quick.soundStrategy != .auto,
        settings: quick
    )
}

func playAudioStreamLiveFacts(
    facts: PlayWindowFacts,
    telemetry: ScreenMediaTelemetry,
    words: L10n = .app
) -> [PlayAudioStreamFactRow] {
    let status = resolveAudioStreamStatus(facts: facts, health: telemetry.audioHealth, words: words)
    let format = formatLiveOpusLine(facts: facts, health: telemetry.audioHealth, words: words)
    let capture = formatLiveCaptureLine(facts: facts.audioStream, words: words)
    var rows = [
        PlayAudioStreamFactRow(id: "status", label: words.audioStreamStatusLabel, value: status.text, tone: status.tone),
        PlayAudioStreamFactRow(id: "format", label: words.audioStreamFormatLabel, value: format, tone: DishTheme.onSurface),
        PlayAudioStreamFactRow(id: "capture", label: words.audioStreamCaptureLabel, value: capture, tone: DishTheme.onSurface)
    ]
    let showLocalHealth = facts.audioStream.receivingSound && !facts.audioStream.locallyMuted
    if showLocalHealth, telemetry.audioHealth.targetFrames > 0 {
        let queuedMs = Int((Double(telemetry.audioHealth.queuedFrames) / 48.0).rounded())
        let targetMs = Int((Double(telemetry.audioHealth.targetFrames) / 48.0).rounded())
        rows.append(
            PlayAudioStreamFactRow(
                id: "buffer",
                label: words.audioStreamBufferLabel,
                value: words.audioStreamBufferMs(max(0, queuedMs), max(1, targetMs)),
                tone: DishTheme.onSurface
            )
        )
    }
    if showLocalHealth, telemetry.audioHealth.isPlaying {
        let count = telemetry.audioHealth.underruns
        rows.append(
            PlayAudioStreamFactRow(
                id: "underruns",
                label: words.audioStreamUnderrunsLabel,
                value: String(count),
                tone: count > 0 ? DishTheme.warning : DishTheme.onSurface
            )
        )
    }
    return rows
}

func streamSoundStrategyLabel(_ strategy: StreamSoundStrategyPreference, words: L10n = .app) -> String {
    switch strategy {
    case .auto: words.auto
    case .virtualSink: words.virtualSound
    case .loopbackShared: words.sharedSpeakers
    }
}

private func soundStrategyHelpText(_ strategy: StreamSoundStrategyPreference, words: L10n) -> String {
    switch strategy {
    case .auto: words.audioStreamCaptureHelpAuto
    case .virtualSink: words.audioStreamCaptureHelpVirtual
    case .loopbackShared: words.audioStreamCaptureHelpShared
    }
}

private func resolveAudioStreamStatus(
    facts: PlayWindowFacts,
    health: ScreenAudioHealthSnapshot,
    words: L10n
) -> (text: String, tone: Color) {
    if !facts.hostSoundSupported {
        return (words.soundNotSupported, DishTheme.warning)
    }
    if facts.audioStream.receivingSound {
        if facts.audioStream.locallyMuted || health.locallyMuted {
            return (words.audioStreamMutedLocally, DishTheme.muted)
        }
        return health.isPlaying ? (words.audioStreamPlaying, DishTheme.success) : (words.audioStreamWaiting, DishTheme.primary)
    }
    if facts.audioOn == .cast, let target = facts.audioStream.castTargetName, !target.isEmpty {
        return (words.audioStreamPlayingOnTarget(target), DishTheme.muted)
    }
    if facts.audioOn == .other {
        return (words.audioStreamOtherDevice, DishTheme.muted)
    }
    return (words.audioStreamOff, DishTheme.muted)
}

private func formatLiveOpusLine(
    facts: PlayWindowFacts,
    health: ScreenAudioHealthSnapshot,
    words: L10n
) -> String {
    guard facts.audioStream.receivingSound || health.isPlaying else {
        return words.audioStreamCaptureInactive
    }
    let ch = health.channels > 0 ? health.channels : max(2, facts.audioStream.channels)
    let layout: String = switch ch {
    case 8: "7.1"
    case 6: "5.1"
    case 1: "1.0"
    default: "2.0"
    }
    let fallbackKbps = ch >= 8 ? 320 : (ch >= 6 ? 256 : (ch == 1 ? 80 : 128))
    let kbps = facts.audioStream.bitrateKbps.flatMap { $0 > 0 ? $0 : nil } ?? fallbackKbps
    return "Opus · 48 kHz · 5 ms · \(layout) · \(kbps) kbps"
}

private func formatLiveCaptureLine(facts: PlayAudioStreamFacts, words: L10n) -> String {
    let base: String = switch facts.activeStrategy {
    case .virtualSink: words.virtualSound
    case .loopbackShared: words.sharedSpeakers
    case .auto, .unknown, nil: words.audioStreamCaptureInactive
    }
    guard let periodMs = facts.hostPeriodMs, periodMs > 0, facts.activeStrategy != nil else {
        return base
    }
    let formatted = periodMs.rounded() == periodMs
        ? "\(Int(periodMs.rounded())) ms"
        : String(format: "%.1f ms", locale: Locale(identifier: "en_US_POSIX"), periodMs)
    return "\(base) · \(formatted)"
}
