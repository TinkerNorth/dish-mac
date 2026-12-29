// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishTokens
import SwiftUI

/// Concrete 10-knob Stream Settings form (D-103) shared by Global `Settings › Streaming`
/// and the live Play Command Overlay `Quality` popover (`This session`).
struct StreamQuickSettingsForm: View {
    let visual: StreamQuickSettingsVisual
    let onChange: (StreamQuickSettings) -> Void
    let onReset: () -> Void
    var onSaveForGame: (() -> Void)?
    var onSaveForPc: (() -> Void)?

    var body: some View {
        VStack(alignment: .leading, spacing: DishSpace.s4) {
            headerSummary
            videoPickers
            pipelinePickers
            notesAndActions
        }
    }

    private var headerSummary: some View {
        VStack(alignment: .leading, spacing: DishSpace.s1) {
            if visual.isVideoOnly {
                Text(visual.sectionTitle)
                    .dishFont(.heading)
                    .foregroundColor(DishTheme.onSurface)
            }
            Text(visual.autoSummary)
                .dishFont(.monoDetail, tabular: true)
                .foregroundColor(DishTheme.muted)
                .fixedSize(horizontal: false, vertical: true)
            if let subtitle = visual.subtitle {
                Text(subtitle)
                    .dishFont(.caption)
                    .foregroundColor(DishTheme.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var videoPickers: some View {
        VStack(alignment: .leading, spacing: DishSpace.s3) {
            concretePicker(visual.labels.resolution, options: visual.resolutionOptions, keyPath: \.resolution)
            concretePicker(visual.labels.refresh, options: visual.refreshOptions, keyPath: \.refresh)
            concretePicker(visual.labels.hdr, options: visual.hdrOptions, keyPath: \.hdr)
            concretePicker(visual.labels.bitrate, options: visual.bitrateOptions, keyPath: \.maxBitrateKbps)
            StreamBitrateGuideSection(visual: visual.bitrateGuide)
            concretePicker(visual.labels.pacing, options: visual.pacingOptions, keyPath: \.pacingMode)
        }
    }

    private var pipelinePickers: some View {
        VStack(alignment: .leading, spacing: DishSpace.s3) {
            concretePicker(visual.labels.codec, options: visual.codecOptions, keyPath: \.codec)
            concretePicker(visual.labels.color, options: visual.colorOptions, keyPath: \.color)
            if !visual.audioOptions.isEmpty {
                concretePicker(visual.labels.audio, options: visual.audioOptions, keyPath: \.soundFormat)
            }
            if !visual.soundStrategyOptions.isEmpty {
                concretePicker(visual.labels.soundStrategy, options: visual.soundStrategyOptions, keyPath: \.soundStrategy)
            }
            concretePicker(visual.labels.displayStrategy, options: visual.displayStrategyOptions, keyPath: \.displayStrategy)
            concretePicker(visual.labels.sessionMode, options: visual.sessionModeOptions, keyPath: \.sessionMode)
        }
    }

    @ViewBuilder
    private var notesAndActions: some View {
        if let helper = visual.liveHelperNote {
            Text(helper)
                .dishFont(.caption)
                .foregroundColor(DishTheme.warning)
                .fixedSize(horizontal: false, vertical: true)
        }
        if let unsupported = visual.unsupportedNote {
            Text(unsupported)
                .dishFont(.caption)
                .foregroundColor(DishTheme.muted)
                .fixedSize(horizontal: false, vertical: true)
        }
        if let scope = visual.scopeLabel {
            Divider().background(DishTheme.outline)
            liveScopeFooter(scope: scope)
        } else if visual.canReset {
            HStack {
                Spacer(minLength: 0)
                Button(visual.resetLabel, action: onReset)
                    .buttonStyle(.bordered)
                    .buttonBorderShape(.roundedRectangle(radius: DishSize.controlRadius))
                    .controlSize(.small)
            }
        }
    }

    private func liveScopeFooter(scope: String) -> some View {
        VStack(alignment: .leading, spacing: DishSpace.s3) {
            Text(scope)
                .dishFont(.caption)
                .foregroundColor(DishTheme.muted)
            FlowLayout(spacing: DishSpace.s2) {
                if let saveGameLabel = visual.saveForGameLabel, let onSaveForGame {
                    Button(saveGameLabel, action: onSaveForGame)
                        .buttonStyle(.borderedProminent)
                        .tint(DishTheme.primary)
                        .buttonBorderShape(.roundedRectangle(radius: DishSize.controlRadius))
                        .controlSize(.small)
                }
                if let savePcLabel = visual.saveForPcLabel, let onSaveForPc {
                    Button(savePcLabel, action: onSaveForPc)
                        .buttonStyle(.bordered)
                        .buttonBorderShape(.roundedRectangle(radius: DishSize.controlRadius))
                        .controlSize(.small)
                }
                if visual.canReset {
                    Button(visual.resetLabel, action: onReset)
                        .buttonStyle(.bordered)
                        .buttonBorderShape(.roundedRectangle(radius: DishSize.controlRadius))
                        .controlSize(.small)
                }
            }
        }
    }

    private func concretePicker<Value: Hashable>(
        _ label: String,
        options: [StreamPickerOption<Value>],
        keyPath: WritableKeyPath<StreamQuickSettings, Value>
    ) -> some View {
        Picker(label, selection: binding(keyPath)) {
            ForEach(options) { option in
                Text(option.label).tag(option.value)
            }
        }
        .pickerStyle(.menu)
    }

    private func binding<Value: Equatable>(
        _ keyPath: WritableKeyPath<StreamQuickSettings, Value>
    ) -> Binding<Value> {
        Binding(
            get: { visual.settings[keyPath: keyPath] },
            set: { nextValue in
                var updated = visual.settings
                updated[keyPath: keyPath] = nextValue
                onChange(updated)
            }
        )
    }
}

/// Sparse 10-knob Stream Settings override form (D-103) shared by Per-PC
/// (`PcDetailStreamQualityCard`) and Per-Game (`GameInspectorView`).
struct StreamSettingsOverrideForm: View {
    let visual: StreamSettingsOverrideVisual
    let onChange: (StreamSettingsOverride) -> Void
    let onReset: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: DishSpace.s4) {
            Text(visual.autoSummary)
                .dishFont(.monoDetail, tabular: true)
                .foregroundColor(DishTheme.muted)
                .fixedSize(horizontal: false, vertical: true)
            videoOverridePickers
            pipelineOverridePickers
            if let unsupported = visual.unsupportedNote {
                Text(unsupported)
                    .dishFont(.caption)
                    .foregroundColor(DishTheme.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if visual.canReset {
                HStack {
                    Spacer(minLength: 0)
                    Button(visual.resetLabel, action: onReset)
                        .buttonStyle(.bordered)
                        .buttonBorderShape(.roundedRectangle(radius: DishSize.controlRadius))
                        .controlSize(.small)
                }
            }
        }
    }

    private var videoOverridePickers: some View {
        VStack(alignment: .leading, spacing: DishSpace.s3) {
            overridePicker(visual.labels.resolution, options: visual.resolutionOptions, keyPath: \.resolution)
            overridePicker(visual.labels.refresh, options: visual.refreshOptions, keyPath: \.refresh)
            overridePicker(visual.labels.hdr, options: visual.hdrOptions, keyPath: \.hdr)
            overridePicker(visual.labels.bitrate, options: visual.bitrateOptions, keyPath: \.maxBitrateKbps)
            StreamBitrateGuideSection(visual: visual.bitrateGuide)
            overridePicker(visual.labels.pacing, options: visual.pacingOptions, keyPath: \.pacingMode)
        }
    }

    private var pipelineOverridePickers: some View {
        VStack(alignment: .leading, spacing: DishSpace.s3) {
            overridePicker(visual.labels.codec, options: visual.codecOptions, keyPath: \.codec)
            overridePicker(visual.labels.color, options: visual.colorOptions, keyPath: \.color)
            overridePicker(visual.labels.audio, options: visual.audioOptions, keyPath: \.soundFormat)
            if !visual.soundStrategyOptions.isEmpty {
                overridePicker(visual.labels.soundStrategy, options: visual.soundStrategyOptions, keyPath: \.soundStrategy)
            }
            overridePicker(visual.labels.displayStrategy, options: visual.displayStrategyOptions, keyPath: \.displayStrategy)
            overridePicker(visual.labels.sessionMode, options: visual.sessionModeOptions, keyPath: \.sessionMode)
        }
    }

    private func overridePicker<Value: Hashable>(
        _ label: String,
        options: [StreamOptionalOption<Value>],
        keyPath: WritableKeyPath<StreamSettingsOverride, Value?>
    ) -> some View {
        Picker(label, selection: binding(keyPath)) {
            ForEach(options) { option in
                Text(option.label).tag(option.value)
            }
        }
        .pickerStyle(.menu)
    }

    private func binding<Value: Equatable>(
        _ keyPath: WritableKeyPath<StreamSettingsOverride, Value?>
    ) -> Binding<Value?> {
        Binding(
            get: { visual.override[keyPath: keyPath] },
            set: { nextValue in
                var updated = visual.override
                updated[keyPath: keyPath] = nextValue
                onChange(updated)
            }
        )
    }
}

/// Contextual bitrate explanation and collapsible "What each bitrate means" guide.
struct StreamBitrateGuideSection: View {
    let visual: StreamBitrateGuideVisual
    @State private var expanded = false

    var body: some View {
        VStack(alignment: .leading, spacing: DishSpace.s2) {
            Text(visual.explanation)
                .dishFont(.caption)
                .foregroundColor(DishTheme.onSurface)
                .fixedSize(horizontal: false, vertical: true)
            if !visual.guideLines.isEmpty {
                Button(expanded ? visual.hideGuideLabel : visual.showGuideLabel) {
                    expanded.toggle()
                }
                .buttonStyle(.link)
                .controlSize(.small)
                if expanded {
                    VStack(alignment: .leading, spacing: DishSpace.s1) {
                        ForEach(Array(visual.guideLines.enumerated()), id: \.offset) { _, line in
                            Text(line)
                                .dishFont(.caption)
                                .foregroundColor(DishTheme.muted)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
            }
        }
        .padding(DishSpace.s3)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: DishSize.controlRadius, style: .continuous)
                .fill(DishTheme.surfaceDim)
        )
        .overlay(
            RoundedRectangle(cornerRadius: DishSize.controlRadius, style: .continuous)
                .strokeBorder(DishTheme.cardStroke, lineWidth: DishSize.hairline)
        )
    }
}

/// Compact `Default` / `Custom` inheritance badge pill (D-103).
struct StreamInheritanceBadge: View {
    let text: String
    let tone: Color
    let fill: Color

    var body: some View {
        Text(text)
            .dishFont(.caption)
            .foregroundColor(tone)
            .padding(.horizontal, DishSpace.s3)
            .padding(.vertical, DishSpace.s1)
            .background(
                RoundedRectangle(cornerRadius: DishSize.chipRadius, style: .continuous)
                    .fill(fill)
            )
    }
}
