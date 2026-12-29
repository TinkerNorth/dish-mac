// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishEngine
import Foundation
import SwiftUI

enum PlayAudioStreamRouteChoice: String, Equatable, Hashable, CaseIterable, Identifiable {
    case withScreen
    case hereAndPc
    case pcOnly
    case off

    var id: String {
        rawValue
    }

    var multiStreamRoute: MultiStreamAudioRoute {
        switch self {
        case .withScreen: .withStream
        case .hereAndPc: .both
        case .pcOnly: .pcOnly
        case .off: .off
        }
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

/// Pure view model for the Play Command Overlay "Audio stream" popover (D-110, Satellite & Moonlight).
struct PlayAudioStreamVisual: Equatable {
    var title = ""
    var liveStateHeader = ""
    let isMoonlight: Bool
    let hostSupportsSound: Bool
    let receivingSound: Bool
    var routeLabel = ""
    var routeHelp = ""
    let routeChoice: PlayAudioStreamRouteChoice?
    let routeOptions: [StreamPickerOption<PlayAudioStreamRouteChoice>]
    let reclaimSoundActionTitle: String?
    var localLabel = ""
    var localHelp = ""
    let localMuteChoice: PlayAudioLocalMuteChoice
    let localOptions: [StreamPickerOption<PlayAudioLocalMuteChoice>]
    var formatLabel = ""
    var formatHelp = ""
    let formatOptions: [StreamPickerOption<StreamSoundFormatPreference>]
    let capturedMismatchBanner: String?
    var captureLabel = ""
    let captureHelp: String
    let captureLockedNote: String?
    let captureDisabled: Bool
    let captureOptions: [StreamPickerOption<StreamSoundStrategyPreference>]
    var scopeLabel = ""
    let saveForGameLabel: String?
    var saveForPcLabel = ""
    var resetLabel = ""
    let hasCustomAudioSettings: Bool
    let settings: StreamQuickSettings
}

func playAudioStreamVisual(facts: PlayWindowFacts, words: L10n = .app) -> PlayAudioStreamVisual {
    let quick = facts.quickSettings
    let audioFormats = supportedAudioFormats(facts: facts, current: quick.soundFormat)
    let resolvedAutoLayout = channelLayoutLabel(facts.audioStream.outputDeviceMaxChannels, words: words)
    var visual = PlayAudioStreamVisual(
        isMoonlight: facts.isMoonlight,
        hostSupportsSound: facts.hostSoundSupported,
        receivingSound: isAudioReceiving(facts),
        routeChoice: resolveAudioRouteChoice(facts),
        routeOptions: audioRouteOptions(facts: facts, words: words),
        reclaimSoundActionTitle: audioReclaimTitle(facts, words: words),
        localMuteChoice: facts.audioStream.locallyMuted ? .mutedLocally : .active,
        localOptions: [
            StreamPickerOption(value: .active, label: words.audioStreamLocalActive),
            StreamPickerOption(value: .mutedLocally, label: words.audioStreamLocalMuted)
        ],
        formatOptions: audioFormats.map { format in
            let label = format == .auto
                ? words.audioStreamAutoResolvedFormat(resolvedAutoLayout)
                : streamSoundFormatLabel(format, words: words)
            return StreamPickerOption(value: format, label: label)
        },
        capturedMismatchBanner: audioCapturedMismatchBanner(facts: facts, words: words),
        captureHelp: soundStrategyHelpText(quick.soundStrategy, words: words),
        captureLockedNote: facts.audioStream.strategyLockedByHost ? words.audioStreamCaptureLocked : nil,
        captureDisabled: !facts.hostSoundSupported || facts.audioStream.strategyLockedByHost,
        captureOptions: StreamSoundStrategyPreference.allCases.map {
            StreamPickerOption(value: $0, label: streamSoundStrategyLabel($0, words: words))
        },
        saveForGameLabel: audioSaveForGameLabel(facts, words: words),
        hasCustomAudioSettings: quick.soundFormat != .auto
            || (!facts.isMoonlight && quick.soundStrategy != .auto)
            || facts.audioStream.hasSavedAudioOverride,
        settings: quick
    )
    applyPlayAudioLabels(&visual, words: words)
    return visual
}

private func audioRouteOptions(
    facts: PlayWindowFacts,
    words: L10n
) -> [StreamPickerOption<PlayAudioStreamRouteChoice>] {
    if facts.audioStream.supportsDualAudioRoute {
        return [
            StreamPickerOption(value: .withScreen, label: words.audioStreamRouteThisMacOnly),
            StreamPickerOption(value: .hereAndPc, label: words.audioStreamRouteHereAndPc),
            StreamPickerOption(value: .pcOnly, label: words.audioStreamRoutePcSpeakersOnly),
            StreamPickerOption(value: .off, label: words.off)
        ]
    }
    return [
        StreamPickerOption(value: .withScreen, label: words.withTheScreen),
        StreamPickerOption(value: .off, label: words.off)
    ]
}

private func audioCapturedMismatchBanner(facts: PlayWindowFacts, words: L10n) -> String? {
    guard !facts.isMoonlight,
          let captured = facts.audioStream.capturedChannels,
          captured > 0 else { return nil }
    let requested = facts.quickSettings.soundFormat.requestedChannels(
        outputMaxChannels: facts.audioStream.outputDeviceMaxChannels
    )
    guard captured < requested else { return nil }
    return words.audioStreamCapturedMismatch(
        channelLayoutLabel(captured, words: words),
        channelLayoutLabel(requested, words: words)
    )
}

private func channelLayoutLabel(_ channels: Int, words: L10n) -> String {
    switch channels {
    case 8: words.audioSurround71
    case 6: words.audioSurround51
    default: words.audioStereo
    }
}

private func supportedAudioFormats(
    facts: PlayWindowFacts,
    current: StreamSoundFormatPreference
) -> [StreamSoundFormatPreference] {
    StreamSoundFormatPreference.allCases.filter {
        facts.hostCapabilities.supports(soundFormat: $0) || $0 == current
    }
}

private func isAudioReceiving(_ facts: PlayWindowFacts) -> Bool {
    if facts.audioStream.receivingSound {
        return true
    }
    return facts.isMoonlight && facts.hostSoundSupported && facts.audioRoute != .off
}

private func audioReclaimTitle(_ facts: PlayWindowFacts, words: L10n) -> String? {
    guard !facts.isMoonlight, facts.audioOn == .other, facts.hostSoundSupported else { return nil }
    return words.audioStreamBringSoundHere
}

private func audioSaveForGameLabel(_ facts: PlayWindowFacts, words: L10n) -> String? {
    guard !facts.isDesktop, facts.appId != nil else { return nil }
    return words.saveAudioForThisGame
}

private func applyPlayAudioLabels(_ visual: inout PlayAudioStreamVisual, words: L10n) {
    visual.title = words.audioStreamAction
    visual.liveStateHeader = words.audioStreamLiveState
    visual.routeLabel = words.audioStreamRouteLabel
    visual.routeHelp = words.audioStreamRouteHelp
    visual.localLabel = words.audioStreamLocalLabel
    visual.localHelp = words.audioStreamLocalHelp
    visual.formatLabel = words.audioFormatLabel
    visual.formatHelp = words.audioStreamFormatHelp
    visual.captureLabel = words.audioStreamCaptureSectionLabel
    visual.scopeLabel = words.thisSessionScope
    visual.saveForPcLabel = words.saveAudioForThisPc
    visual.resetLabel = words.resetAudioToDefault
}

private func resolveAudioRouteChoice(_ facts: PlayWindowFacts) -> PlayAudioStreamRouteChoice? {
    if facts.audioOn == .other {
        return nil
    }
    if facts.audioStream.supportsDualAudioRoute {
        switch facts.audioStream.audioRouteV8 {
        case .withStream, .deviceOnly: return .withScreen
        case .both: return .hereAndPc
        case .pcOnly: return .pcOnly
        case .off: return .off
        }
    }
    return facts.audioRoute == .off ? .off : .withScreen
}

func playAudioStreamLiveFacts(
    facts: PlayWindowFacts,
    telemetry: ScreenMediaTelemetry,
    words: L10n = .app
) -> [PlayAudioStreamFactRow] {
    let status = resolveAudioStreamStatus(facts: facts, health: telemetry.audioHealth, words: words)
    let format = formatLiveCodecLine(facts: facts, health: telemetry.audioHealth, words: words)
    var rows = [
        PlayAudioStreamFactRow(id: "status", label: words.audioStreamStatusLabel, value: status.text, tone: status.tone),
        PlayAudioStreamFactRow(id: "format", label: words.audioStreamFormatLabel, value: format, tone: DishTheme.onSurface)
    ]
    if !facts.audioStream.outputDeviceName.isEmpty {
        let outLayout = shortChannelLayout(facts.audioStream.outputDeviceMaxChannels)
        rows.append(
            PlayAudioStreamFactRow(
                id: "outputDevice",
                label: words.audioStreamOutputDeviceLabel,
                value: "\(facts.audioStream.outputDeviceName) (\(outLayout))",
                tone: DishTheme.onSurface
            )
        )
    }
    if !facts.isMoonlight {
        let capture = formatLiveCaptureLine(facts: facts.audioStream, words: words)
        rows.append(
            PlayAudioStreamFactRow(id: "capture", label: words.audioStreamCaptureLabel, value: capture, tone: DishTheme.onSurface)
        )
    }
    appendAudioBufferRows(&rows, facts: facts, health: telemetry.audioHealth, words: words)
    return rows
}

private func appendAudioBufferRows(
    _ rows: inout [PlayAudioStreamFactRow],
    facts: PlayWindowFacts,
    health: ScreenAudioHealthSnapshot,
    words: L10n
) {
    let showLocalHealth = facts.audioStream.receivingSound && !facts.audioStream.locallyMuted
    if showLocalHealth, facts.audioStream.localBufferFrames > 0 {
        let hwMs = max(1, Int((Double(facts.audioStream.localBufferFrames) / 48.0).rounded()))
        rows.append(
            PlayAudioStreamFactRow(
                id: "hwBuffer",
                label: words.audioStreamHardwareBufferLabel,
                value: words.audioStreamHardwareBufferMs(hwMs, facts.audioStream.localBufferFrames),
                tone: DishTheme.onSurface
            )
        )
    }
    if showLocalHealth, health.targetFrames > 0 {
        let queuedMs = Int((Double(health.queuedFrames) / 48.0).rounded())
        let targetMs = Int((Double(health.targetFrames) / 48.0).rounded())
        rows.append(
            PlayAudioStreamFactRow(
                id: "buffer",
                label: words.audioStreamBufferLabel,
                value: words.audioStreamBufferMs(max(0, queuedMs), max(1, targetMs)),
                tone: DishTheme.onSurface
            )
        )
    }
    if showLocalHealth, health.isPlaying {
        let count = health.underruns
        rows.append(
            PlayAudioStreamFactRow(
                id: "underruns",
                label: words.audioStreamUnderrunsLabel,
                value: String(count),
                tone: count > 0 ? DishTheme.warning : DishTheme.onSurface
            )
        )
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

private func formatLiveCodecLine(
    facts: PlayWindowFacts,
    health: ScreenAudioHealthSnapshot,
    words: L10n
) -> String {
    guard facts.audioStream.receivingSound || health.isPlaying else {
        return words.audioStreamCaptureInactive
    }
    let ch = health.isPlaying && health.channels > 0 ? health.channels : max(2, facts.audioStream.channels)
    let layout = shortChannelLayout(ch)
    if facts.audioStream.isPcm16 || health.isPcm16 {
        return "PCM16 · 48 kHz · 5 ms · \(layout)"
    }
    let fallbackKbps = ch >= 8 ? 320 : (ch >= 6 ? 256 : (ch == 1 ? 80 : 128))
    let kbps = facts.audioStream.bitrateKbps.flatMap { $0 > 0 ? $0 : nil } ?? fallbackKbps
    return "Opus · 48 kHz · 5 ms · \(layout) · \(kbps) kbps"
}

private func shortChannelLayout(_ channels: Int) -> String {
    switch channels {
    case 8: "7.1"
    case 6: "5.1"
    case 1: "1.0"
    default: "2.0"
    }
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
