// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishEngine
import DishTokens
import SwiftUI

/// Isolated 2 Hz leaf view rendering the opt-in non-interactive D-96 / D-101 Telemetry HUD
/// (`Off | Compact | Full`). Observing `model.playTelemetryHud` and
/// `model.playPerStageTelemetryHud` exclusively inside this leaf guarantees
/// `PlayWindowView` never recomposes at 2 Hz or 60 Hz during live streaming.
struct PlayTelemetryHudLeaf: View {

    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let overlayVisible: Bool

    private let words = L10n.app

    private var state: PlayTelemetryHudState? {
        playTelemetryHudLeafState(
            mode: model.playTelemetryHudMode,
            telemetry: model.playTelemetryHud,
            perStage: model.playPerStageTelemetryHud,
            words: words
        )
    }

    var body: some View {
        if let hud = state {
            VStack(alignment: .leading, spacing: DishSpace.s1) {
                ForEach(Array(hud.lines.enumerated()), id: \.offset) { _, line in
                    Text(line)
                        .dishFont(.monoDetail, tabular: true)
                        .foregroundColor(DishTheme.artOnScrim)
                        .lineLimit(1)
                }
            }
            .padding(.horizontal, DishSpace.s4)
            .padding(.vertical, DishSpace.s3)
            .background(
                RoundedRectangle(cornerRadius: DishSize.tileRadius, style: .continuous)
                    .fill(DishTheme.telemetryHudFill)
            )
            .overlay(
                RoundedRectangle(cornerRadius: DishSize.tileRadius, style: .continuous)
                    .strokeBorder(DishTheme.telemetryHudBorder, lineWidth: DishSize.hairline)
            )
            .padding(.leading, DishSize.playPillTopInset)
            .padding(
                .top,
                overlayVisible
                    ? DishSize.playPillTopInset + DishSize.playTelemetryClearance
                    : DishSize.playPillTopInset
            )
            .animation(reduceMotion ? nil : .easeInOut(duration: DishMotion.normal), value: overlayVisible)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }
}

/// Isolated `Off | Compact | Full` cycle button leaf inside the bottom command bar.
struct PlayTelemetryToggleLeaf: View {

    @Environment(AppModel.self) private var model
    private let words = L10n.app

    private var state: PlayTelemetryToggleState {
        playTelemetryToggleState(mode: model.playTelemetryHudMode, words: words)
    }

    var body: some View {
        let current = state
        Button(action: model.togglePlayTelemetryHud) {
            HStack(spacing: DishSpace.s2) {
                Image(systemName: "waveform.path.ecg")
                    .dishFont(.detail)
                Text(current.label)
                    .dishFont(.detail)
            }
        }
        .buttonStyle(.bordered)
        .tint(current.tint)
        .buttonBorderShape(.roundedRectangle(radius: DishSize.controlRadius))
    }
}
