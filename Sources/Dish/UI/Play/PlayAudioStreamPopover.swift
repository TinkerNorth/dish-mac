// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishEngine
import DishTokens
import SwiftUI

/// Callbacks for the Play Command Overlay "Audio stream" popover.
struct PlayAudioStreamActions {
    let onSelectRoute: (PlayAudioStreamRouteChoice) -> Void
    let onReclaimSoundHere: () -> Void
    let onSelectLocalMute: (PlayAudioLocalMuteChoice) -> Void
    let onChangeQuickSettings: (StreamQuickSettings) -> Void
    let onResetAudioDefaults: () -> Void
    let onSaveForGame: () -> Void
    let onSaveForPc: () -> Void
}

/// Rich Satellite Audio stream popover matching `StreamQuickSettingsForm`:
/// observes 2 Hz live audio health exclusively inside its own leaf card so
/// `PlayWindowView` never recomposes at 2 Hz.
struct PlayAudioStreamPopover: View {

    @Environment(PlaySessionStore.self) private var playSession
    let visual: PlayAudioStreamVisual
    let actions: PlayAudioStreamActions

    private let words = L10n.app

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: DishSpace.s4) {
                Text(visual.title)
                    .dishFont(.heading)
                    .foregroundColor(DishTheme.onSurface)
                liveStateCard
                if let mismatch = visual.capturedMismatchBanner {
                    Text(mismatch)
                        .dishFont(.caption)
                        .foregroundColor(DishTheme.warning)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if !visual.isMoonlight {
                    routeControl
                }
                localMuteControl
                formatControl
                if !visual.isMoonlight {
                    captureControl
                }
                Divider().background(DishTheme.outline)
                scopeFooter
            }
            .padding(DishSpace.s5)
        }
        .frame(minWidth: DishSize.overlayWidth, maxHeight: DishSize.sheetMaxWidth)
    }

    private var liveStateCard: some View {
        let rows = playAudioStreamLiveFacts(facts: playSession.window, telemetry: playSession.telemetry, words: words)
        return VStack(alignment: .leading, spacing: DishSpace.s2) {
            Text(visual.liveStateHeader)
                .dishFont(.caption)
                .foregroundColor(DishTheme.muted)
            ForEach(rows) { row in
                HStack(spacing: DishSpace.s3) {
                    Text(row.label)
                        .dishFont(.caption)
                        .foregroundColor(DishTheme.muted)
                    Spacer(minLength: DishSpace.s2)
                    Text(row.value)
                        .dishFont(.monoDetail, tabular: true)
                        .foregroundColor(row.tone)
                        .lineLimit(1)
                }
            }
        }
        .padding(DishSpace.s4)
        .background(
            RoundedRectangle(cornerRadius: DishSize.controlRadius, style: .continuous)
                .fill(DishTheme.surfaceDim)
        )
        .overlay(
            RoundedRectangle(cornerRadius: DishSize.controlRadius, style: .continuous)
                .strokeBorder(DishTheme.cardStroke, lineWidth: DishSize.hairline)
        )
    }

    private var routeControl: some View {
        VStack(alignment: .leading, spacing: DishSpace.s2) {
            Picker(
                visual.routeLabel,
                selection: Binding<PlayAudioStreamRouteChoice?>(
                    get: { visual.routeChoice },
                    set: { choice in
                        if let choice {
                            actions.onSelectRoute(choice)
                        }
                    }
                )
            ) {
                ForEach(visual.routeOptions) { option in
                    Text(option.label).tag(Optional(option.value))
                }
            }
            .pickerStyle(.segmented)
            .disabled(!visual.hostSupportsSound)
            if let reclaim = visual.reclaimSoundActionTitle {
                Button(reclaim, action: actions.onReclaimSoundHere)
                    .buttonStyle(.borderedProminent)
                    .tint(DishTheme.primary)
                    .buttonBorderShape(.roundedRectangle(radius: DishSize.controlRadius))
                    .controlSize(.small)
            }
            Text(visual.routeHelp)
                .dishFont(.caption)
                .foregroundColor(DishTheme.muted)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var localMuteControl: some View {
        VStack(alignment: .leading, spacing: DishSpace.s1) {
            Picker(
                visual.localLabel,
                selection: Binding(
                    get: { visual.localMuteChoice },
                    set: { actions.onSelectLocalMute($0) }
                )
            ) {
                ForEach(visual.localOptions) { option in
                    Text(option.label).tag(option.value)
                }
            }
            .pickerStyle(.segmented)
            .disabled(!visual.receivingSound)
            Text(visual.localHelp)
                .dishFont(.caption)
                .foregroundColor(DishTheme.muted)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var formatControl: some View {
        VStack(alignment: .leading, spacing: DishSpace.s1) {
            Picker(
                visual.formatLabel,
                selection: Binding(
                    get: { visual.settings.soundFormat },
                    set: { next in
                        var updated = visual.settings
                        updated.soundFormat = next
                        actions.onChangeQuickSettings(updated)
                    }
                )
            ) {
                ForEach(visual.formatOptions) { option in
                    Text(option.label).tag(option.value)
                }
            }
            .pickerStyle(.menu)
            .disabled(!visual.hostSupportsSound)
            Text(visual.formatHelp)
                .dishFont(.caption)
                .foregroundColor(DishTheme.muted)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var captureControl: some View {
        VStack(alignment: .leading, spacing: DishSpace.s1) {
            Picker(
                visual.captureLabel,
                selection: Binding(
                    get: { visual.settings.soundStrategy },
                    set: { next in
                        var updated = visual.settings
                        updated.soundStrategy = next
                        actions.onChangeQuickSettings(updated)
                    }
                )
            ) {
                ForEach(visual.captureOptions) { option in
                    Text(option.label).tag(option.value)
                }
            }
            .pickerStyle(.menu)
            .disabled(visual.captureDisabled)
            if let lockedNote = visual.captureLockedNote {
                Text(lockedNote)
                    .dishFont(.caption)
                    .foregroundColor(DishTheme.warning)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Text(visual.captureHelp)
                .dishFont(.caption)
                .foregroundColor(DishTheme.muted)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var scopeFooter: some View {
        VStack(alignment: .leading, spacing: DishSpace.s3) {
            Text(visual.scopeLabel)
                .dishFont(.caption)
                .foregroundColor(DishTheme.muted)
            FlowLayout(spacing: DishSpace.s2) {
                if let saveGame = visual.saveForGameLabel {
                    Button(saveGame, action: actions.onSaveForGame)
                        .buttonStyle(.borderedProminent)
                        .tint(DishTheme.primary)
                        .buttonBorderShape(.roundedRectangle(radius: DishSize.controlRadius))
                        .controlSize(.small)
                }
                Button(visual.saveForPcLabel, action: actions.onSaveForPc)
                    .buttonStyle(.bordered)
                    .buttonBorderShape(.roundedRectangle(radius: DishSize.controlRadius))
                    .controlSize(.small)
                if visual.hasCustomAudioSettings {
                    Button(visual.resetLabel, action: actions.onResetAudioDefaults)
                        .buttonStyle(.bordered)
                        .buttonBorderShape(.roundedRectangle(radius: DishSize.controlRadius))
                        .controlSize(.small)
                }
            }
        }
    }
}
