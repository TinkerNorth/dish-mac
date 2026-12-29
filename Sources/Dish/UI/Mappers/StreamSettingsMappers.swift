// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishEngine
import Foundation
import SwiftUI

/// Picker option for a concrete D-103 stream setting (Global defaults & Live session).
struct StreamPickerOption<Value: Hashable>: Equatable, Identifiable {
    let value: Value
    let label: String

    var id: Value {
        value
    }
}

/// Picker option for a sparse D-103 override (`nil` inherits parent tier `Default (<value>)`).
struct StreamOptionalOption<Value: Hashable>: Equatable, Identifiable {
    let value: Value?
    let label: String

    var id: String {
        value.map { "custom:\($0)" } ?? "inherited"
    }
}

/// All 11 localized knob labels shared by Global, Per-PC, Per-Game, and Live forms (D-103, D-105).
struct StreamSettingsLabels: Equatable {
    let resolution: String
    let refresh: String
    let bitrate: String
    let hdr: String
    let pacing: String
    let codec: String
    let color: String
    let audio: String
    let soundStrategy: String
    let displayStrategy: String
    let sessionMode: String
}

/// Pure visual configuration for concrete 11-knob Stream Settings
/// (`Settings › Streaming` defaults and Play Command Overlay live `Quality` popover).
struct StreamQuickSettingsVisual: Equatable {
    let sectionTitle: String
    let subtitle: String?
    let autoSummary: String
    let labels: StreamSettingsLabels
    let resolutionOptions: [StreamPickerOption<StreamResolutionPreset>]
    let refreshOptions: [StreamPickerOption<StreamRefreshPreset>]
    let bitrateOptions: [StreamPickerOption<Int>]
    let hdrOptions: [StreamPickerOption<StreamHdrPreference>]
    let pacingOptions: [StreamPickerOption<ScreenFramePacingMode>]
    let codecOptions: [StreamPickerOption<StreamCodecPreference>]
    let colorOptions: [StreamPickerOption<StreamColorPreference>]
    let audioOptions: [StreamPickerOption<StreamSoundFormatPreference>]
    let soundStrategyOptions: [StreamPickerOption<StreamSoundStrategyPreference>]
    let displayStrategyOptions: [StreamPickerOption<StreamDisplayStrategyPreference>]
    let sessionModeOptions: [StreamPickerOption<StreamSessionModePreference>]
    let unsupportedNote: String?
    let liveHelperNote: String?
    let scopeLabel: String?
    let saveForGameLabel: String?
    let saveForPcLabel: String?
    let resetLabel: String
    let canReset: Bool
    let isVideoOnly: Bool
    let bitrateGuide: StreamBitrateGuideVisual
    let settings: StreamQuickSettings
}

/// Pure visual configuration for sparse 11-knob Stream Settings overrides
/// (Per-PC `PcDetailStreamQualityCard` and Per-Game Library Inspector `Game settings`).
struct StreamSettingsOverrideVisual: Equatable {
    let sectionTitle: String
    let badgeText: String
    let badgeTone: Color
    let badgeFill: Color
    let isCustomized: Bool
    let autoSummary: String
    let labels: StreamSettingsLabels
    let resolutionOptions: [StreamOptionalOption<StreamResolutionPreset>]
    let refreshOptions: [StreamOptionalOption<StreamRefreshPreset>]
    let bitrateOptions: [StreamOptionalOption<Int>]
    let hdrOptions: [StreamOptionalOption<StreamHdrPreference>]
    let pacingOptions: [StreamOptionalOption<ScreenFramePacingMode>]
    let codecOptions: [StreamOptionalOption<StreamCodecPreference>]
    let colorOptions: [StreamOptionalOption<StreamColorPreference>]
    let audioOptions: [StreamOptionalOption<StreamSoundFormatPreference>]
    let soundStrategyOptions: [StreamOptionalOption<StreamSoundStrategyPreference>]
    let displayStrategyOptions: [StreamOptionalOption<StreamDisplayStrategyPreference>]
    let sessionModeOptions: [StreamOptionalOption<StreamSessionModePreference>]
    let unsupportedNote: String?
    let resetLabel: String
    let canReset: Bool
    let bitrateGuide: StreamBitrateGuideVisual
    let override: StreamSettingsOverride
    let parent: StreamQuickSettings
}

/// Canonical D-105 11-stop bitrate ladder (`0` = Auto, `5` to `250 Mbps`).
let canonicalBitratePresetsKbps: [Int] = [
    0, 5000, 10000, 20000, 35000, 50000,
    80000, 100_000, 150_000, 200_000, 250_000
]

func autoDisplaySummaryText(_ metrics: ScreenDisplayMetrics, words: L10n = .app) -> String {
    let summary = StreamSettingsCascade.formatDisplaySummary(
        width: metrics.width,
        height: metrics.height,
        refreshHz: metrics.refreshHz,
        hdr10: metrics.supportsHdr10,
        hdr10Label: words.hdr10Label,
        sdrLabel: words.sdrLabel
    )
    return words.autoDisplaySummary(summary)
}

func streamSettingsLabels(words: L10n = .app) -> StreamSettingsLabels {
    StreamSettingsLabels(
        resolution: words.resolutionLabel,
        refresh: words.refreshRateLabel,
        bitrate: words.bitrateLabel,
        hdr: words.hdrLabel,
        pacing: words.framePacingLabel,
        codec: words.codecLabel,
        color: words.colorLabel,
        audio: words.audioFormatLabel,
        soundStrategy: words.audioStreamCaptureSectionLabel,
        displayStrategy: words.displayStrategyLabel,
        sessionMode: words.sessionModeLabel
    )
}

/// Builds the concrete 10-knob visual used by Global `Settings › Streaming` and Live Play Overlay.
func streamQuickSettingsVisual(
    _ quickSettings: StreamQuickSettings,
    displayMetrics: ScreenDisplayMetrics = ScreenDisplayMetrics(),
    gate: StreamHostCapabilityGate = .unrestricted,
    sectionTitle: String? = nil,
    subtitle: String? = nil,
    liveHelperCode: String? = nil,
    isLiveSession: Bool = false,
    isVideoOnly: Bool = false,
    canSaveForGame: Bool = false,
    words: L10n = .app
) -> StreamQuickSettingsVisual {
    let options = buildConcreteOptions(settings: quickSettings, gate: gate, words: words)
    return StreamQuickSettingsVisual(
        sectionTitle: sectionTitle ?? (isVideoOnly ? words.videoStreamAction : words.streamQualitySection),
        subtitle: subtitle,
        autoSummary: autoDisplaySummaryText(displayMetrics, words: words),
        labels: streamSettingsLabels(words: words),
        resolutionOptions: options.resolution,
        refreshOptions: options.refresh,
        bitrateOptions: options.bitrate,
        hdrOptions: options.hdr,
        pacingOptions: options.pacing,
        codecOptions: options.codec,
        colorOptions: options.color,
        audioOptions: isVideoOnly ? [] : options.audio,
        soundStrategyOptions: isVideoOnly ? [] : options.soundStrategy,
        displayStrategyOptions: options.displayStrategy,
        sessionModeOptions: options.sessionMode,
        unsupportedNote: capabilityRestrictionNote(gate: gate, words: words),
        liveHelperNote: mappedLiveHelperNote(liveHelperCode, words: words),
        scopeLabel: isLiveSession ? words.thisSessionScope : nil,
        saveForGameLabel: isLiveSession && canSaveForGame
            ? (isVideoOnly ? words.saveVideoForThisGame : words.saveForThisGame)
            : nil,
        saveForPcLabel: isLiveSession
            ? (isVideoOnly ? words.saveVideoForThisPc : words.saveForThisPc)
            : nil,
        resetLabel: isVideoOnly ? words.resetVideoToDefault : words.resetToDefault,
        canReset: isLiveSession || !quickSettings.isAllAuto,
        isVideoOnly: isVideoOnly,
        bitrateGuide: streamBitrateGuideVisual(
            effectiveSettings: quickSettings,
            displayMetrics: displayMetrics,
            gate: gate,
            words: words
        ),
        settings: quickSettings
    )
}

/// Builds the sparse 10-knob override visual used by Per-PC and Per-Game surfaces (D-103).
func streamSettingsOverrideVisual(
    override: StreamSettingsOverride,
    parent: StreamQuickSettings,
    displayMetrics: ScreenDisplayMetrics = ScreenDisplayMetrics(),
    gate: StreamHostCapabilityGate = .unrestricted,
    sectionTitle: String,
    words: L10n = .app
) -> StreamSettingsOverrideVisual {
    let customized = !override.isEmpty
    let options = buildOverrideOptions(override: override, parent: parent, gate: gate, words: words)
    return StreamSettingsOverrideVisual(
        sectionTitle: sectionTitle,
        badgeText: customized ? words.customBadge : words.defaultBadge,
        badgeTone: customized ? DishTheme.onPrimaryFill : DishTheme.muted,
        badgeFill: customized ? DishTheme.primaryFill : DishTheme.surfaceDim,
        isCustomized: customized,
        autoSummary: autoDisplaySummaryText(displayMetrics, words: words),
        labels: streamSettingsLabels(words: words),
        resolutionOptions: options.resolution,
        refreshOptions: options.refresh,
        bitrateOptions: options.bitrate,
        hdrOptions: options.hdr,
        pacingOptions: options.pacing,
        codecOptions: options.codec,
        colorOptions: options.color,
        audioOptions: options.audio,
        soundStrategyOptions: options.soundStrategy,
        displayStrategyOptions: options.displayStrategy,
        sessionModeOptions: options.sessionMode,
        unsupportedNote: capabilityRestrictionNote(gate: gate, words: words),
        resetLabel: words.resetToDefault,
        canReset: customized,
        bitrateGuide: streamBitrateGuideVisual(
            effectiveSettings: override.applied(to: parent),
            displayMetrics: displayMetrics,
            gate: gate,
            words: words
        ),
        override: override,
        parent: parent
    )
}

private struct ConcreteOptionSet {
    let resolution: [StreamPickerOption<StreamResolutionPreset>]
    let refresh: [StreamPickerOption<StreamRefreshPreset>]
    let bitrate: [StreamPickerOption<Int>]
    let hdr: [StreamPickerOption<StreamHdrPreference>]
    let pacing: [StreamPickerOption<ScreenFramePacingMode>]
    let codec: [StreamPickerOption<StreamCodecPreference>]
    let color: [StreamPickerOption<StreamColorPreference>]
    let audio: [StreamPickerOption<StreamSoundFormatPreference>]
    let soundStrategy: [StreamPickerOption<StreamSoundStrategyPreference>]
    let displayStrategy: [StreamPickerOption<StreamDisplayStrategyPreference>]
    let sessionMode: [StreamPickerOption<StreamSessionModePreference>]
}

private struct OverrideOptionSet {
    let resolution: [StreamOptionalOption<StreamResolutionPreset>]
    let refresh: [StreamOptionalOption<StreamRefreshPreset>]
    let bitrate: [StreamOptionalOption<Int>]
    let hdr: [StreamOptionalOption<StreamHdrPreference>]
    let pacing: [StreamOptionalOption<ScreenFramePacingMode>]
    let codec: [StreamOptionalOption<StreamCodecPreference>]
    let color: [StreamOptionalOption<StreamColorPreference>]
    let audio: [StreamOptionalOption<StreamSoundFormatPreference>]
    let soundStrategy: [StreamOptionalOption<StreamSoundStrategyPreference>]
    let displayStrategy: [StreamOptionalOption<StreamDisplayStrategyPreference>]
    let sessionMode: [StreamOptionalOption<StreamSessionModePreference>]
}

private func buildConcreteOptions(
    settings: StreamQuickSettings,
    gate: StreamHostCapabilityGate,
    words: L10n
) -> ConcreteOptionSet {
    let bitrates = bitrateChoicesIncluding(settings.maxBitrateKbps)
    return ConcreteOptionSet(
        resolution: StreamResolutionPreset.allCases.map { StreamPickerOption(value: $0, label: streamResolutionLabel($0, words: words)) },
        refresh: StreamRefreshPreset.allCases.map { StreamPickerOption(value: $0, label: streamRefreshLabel($0, words: words)) },
        bitrate: bitrates.map { StreamPickerOption(value: $0, label: streamBitrateLabel($0, words: words)) },
        hdr: supportedHdrPresets(gate: gate, selected: settings.hdr).map {
            StreamPickerOption(value: $0, label: streamHdrLabel($0, words: words))
        },
        pacing: ScreenFramePacingMode.allCases.map { StreamPickerOption(value: $0, label: streamPacingLabel($0, words: words)) },
        codec: supportedCodecs(gate: gate, selected: settings.codec).map {
            StreamPickerOption(value: $0, label: streamCodecLabel($0, words: words))
        },
        color: supportedColors(gate: gate, selected: settings.color).map {
            StreamPickerOption(value: $0, label: streamColorLabel($0, words: words))
        },
        audio: supportedAudioFormats(gate: gate, selected: settings.soundFormat).map {
            StreamPickerOption(value: $0, label: streamSoundFormatLabel($0, words: words))
        },
        soundStrategy: gate.isMoonlight
            ? []
            : StreamSoundStrategyPreference.allCases.map {
                StreamPickerOption(value: $0, label: streamSoundStrategyLabel($0, words: words))
            },
        displayStrategy: supportedDisplayStrategies(gate: gate, selected: settings.displayStrategy).map {
            StreamPickerOption(value: $0, label: streamDisplayStrategyLabel($0, words: words))
        },
        sessionMode: StreamSessionModePreference.allCases.map {
            StreamPickerOption(value: $0, label: streamSessionModeLabel($0, words: words))
        }
    )
}

private func buildOverrideOptions(
    override: StreamSettingsOverride,
    parent: StreamQuickSettings,
    gate: StreamHostCapabilityGate,
    words: L10n
) -> OverrideOptionSet {
    let bitrates = bitrateChoicesIncluding(override.maxBitrateKbps ?? parent.maxBitrateKbps)
    return OverrideOptionSet(
        resolution: optList(parent.resolution, StreamResolutionPreset.allCases, streamResolutionLabel, words),
        refresh: optList(parent.refresh, StreamRefreshPreset.allCases, streamRefreshLabel, words),
        bitrate: optList(parent.maxBitrateKbps, bitrates, streamBitrateLabel, words),
        hdr: optList(parent.hdr, supportedHdrPresets(gate: gate, selected: override.hdr), streamHdrLabel, words),
        pacing: optList(parent.pacingMode, ScreenFramePacingMode.allCases, streamPacingLabel, words),
        codec: optList(parent.codec, supportedCodecs(gate: gate, selected: override.codec), streamCodecLabel, words),
        color: optList(parent.color, supportedColors(gate: gate, selected: override.color), streamColorLabel, words),
        audio: optList(
            parent.soundFormat,
            supportedAudioFormats(gate: gate, selected: override.soundFormat),
            streamSoundFormatLabel,
            words
        ),
        soundStrategy: gate.isMoonlight
            ? []
            : optList(parent.soundStrategy, StreamSoundStrategyPreference.allCases, streamSoundStrategyLabel, words),
        displayStrategy: optList(
            parent.displayStrategy,
            supportedDisplayStrategies(gate: gate, selected: override.displayStrategy),
            streamDisplayStrategyLabel,
            words
        ),
        sessionMode: optList(parent.sessionMode, StreamSessionModePreference.allCases, streamSessionModeLabel, words)
    )
}

private func optList<Value: Hashable>(
    _ parentValue: Value,
    _ values: [Value],
    _ label: (Value, L10n) -> String,
    _ words: L10n
) -> [StreamOptionalOption<Value>] {
    optionalOptions(parentLabel: label(parentValue, words), values: values, label: { label($0, words) }, words: words)
}

// MARK: - Option builders & localized value labels

private func optionalOptions<Value: Hashable>(
    parentLabel: String,
    values: [Value],
    label: (Value) -> String,
    words: L10n
) -> [StreamOptionalOption<Value>] {
    [StreamOptionalOption(value: nil, label: words.defaultInherited(parentLabel))]
        + values.map { StreamOptionalOption(value: $0, label: label($0)) }
}

private func bitrateChoicesIncluding(_ currentKbps: Int) -> [Int] {
    guard currentKbps > 0, !canonicalBitratePresetsKbps.contains(currentKbps) else {
        return canonicalBitratePresetsKbps
    }
    return (canonicalBitratePresetsKbps + [currentKbps]).sorted()
}

private func supportedHdrPresets(
    gate: StreamHostCapabilityGate,
    selected: StreamHdrPreference?
) -> [StreamHdrPreference] {
    StreamHdrPreference.allCases.filter { preset in
        preset != .on || gate.supportsHdr10 || preset == selected
    }
}

private func supportedCodecs(
    gate: StreamHostCapabilityGate,
    selected: StreamCodecPreference?
) -> [StreamCodecPreference] {
    StreamCodecPreference.allCases.filter { codec in
        gate.supports(codec: codec) || codec == selected
    }
}

private func supportedColors(
    gate: StreamHostCapabilityGate,
    selected: StreamColorPreference?
) -> [StreamColorPreference] {
    StreamColorPreference.allCases.filter { color in
        gate.supports(color: color) || color == selected
    }
}

private func supportedAudioFormats(
    gate: StreamHostCapabilityGate,
    selected: StreamSoundFormatPreference?
) -> [StreamSoundFormatPreference] {
    StreamSoundFormatPreference.allCases.filter { format in
        gate.supports(soundFormat: format) || format == selected
    }
}

private func supportedDisplayStrategies(
    gate: StreamHostCapabilityGate,
    selected: StreamDisplayStrategyPreference?
) -> [StreamDisplayStrategyPreference] {
    StreamDisplayStrategyPreference.allCases.filter { strategy in
        gate.supports(displayStrategy: strategy) || strategy == selected
    }
}

private func capabilityRestrictionNote(gate: StreamHostCapabilityGate, words: L10n) -> String? {
    let allSupported = gate.supportsAv1
        && gate.supportsHevc
        && gate.supportsChroma444
        && gate.supportsHdr10
        && gate.supportsVirtualDisplay
        && gate.maxAudioChannels >= 8
    return allSupported ? nil : words.notSupportedOnThisPc
}

private func mappedLiveHelperNote(_ code: String?, words: L10n) -> String? {
    switch code {
    case "restart_required": words.restartStreamToApply
    case "next_launch": words.appliesOnNextLaunch
    default: nil
    }
}
