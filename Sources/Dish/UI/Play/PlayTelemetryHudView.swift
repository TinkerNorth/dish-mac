// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishEngine
import DishTokens
import SwiftUI

/// Isolated 2 Hz leaf view rendering the opt-in non-interactive D-96 / D-101 Telemetry HUD
/// (`Off | Compact | Full`). Observing `playSession.telemetry` and
/// `playSession.perStageTelemetry` exclusively inside this leaf guarantees
/// `PlayWindowView` never recomposes at 2 Hz or 60 Hz during live streaming.
struct PlayTelemetryHudLeaf: View {

    @Environment(PlaySessionStore.self) private var playSession
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let overlayVisible: Bool
    var topSafeInset: CGFloat = 0

    private let words = L10n.app

    private var state: PlayTelemetryHudState? {
        playTelemetryHudLeafState(
            mode: playSession.telemetryHudMode,
            telemetry: playSession.telemetry,
            perStage: playSession.perStageTelemetry,
            words: words
        )
    }

    var body: some View {
        if let hud = state {
            VStack(alignment: .leading, spacing: DishSpace.s1) {
                ForEach(hud.styledLines) { line in
                    Text(line.text)
                        .dishFont(.monoDetail, tabular: true)
                        .foregroundColor(line.tone)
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
            .padding(.top, playTelemetryHudTopPadding(overlayVisible: overlayVisible, topSafeInset: topSafeInset))
            .animation(reduceMotion ? nil : .easeInOut(duration: DishMotion.normal), value: overlayVisible)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }
}

/// Isolated `Off | Compact | Full` cycle button leaf inside the bottom command bar.
struct PlayTelemetryToggleLeaf: View {

    @Environment(PlaySessionStore.self) private var playSession
    private let words = L10n.app

    private var state: PlayTelemetryToggleState {
        playTelemetryToggleState(mode: playSession.telemetryHudMode, words: words)
    }

    var body: some View {
        let current = state
        Button(action: playSession.toggleTelemetryHud) {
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
