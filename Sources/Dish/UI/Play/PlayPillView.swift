// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishTokens
import SwiftUI

/// Floating dark-chrome Play pill centered 16 pt below the Play window top edge (D-94).
/// Never shows `behind`; auto-hides after 3 s of pointer stillness unless a status
/// requires visibility, the pointer hovers it, keyboard focus is on it, or VoiceOver is on.
struct PlayPillView: View {

    let state: PlayWindowState
    let onSoundHere: () -> Void
    let onToggleFullScreen: () -> Void
    let onCloseApp: () -> Void
    let onStop: () -> Void
    let onHoverChange: (Bool) -> Void

    var body: some View {
        HStack(spacing: DishSpace.s4) {
            Text(state.pillTitle)
                .dishFont(.heading)
                .foregroundColor(DishTheme.onSurface)
                .lineLimit(1)

            if let status = state.pillStatus {
                HStack(spacing: DishSpace.s2) {
                    statusMark(status.mark)
                    Text(status.text)
                        .dishFont(.detail)
                        .foregroundColor(status.tone)
                        .lineLimit(1)
                }
            }

            Menu {
                if let sound = state.soundItem {
                    Button(sound.title, action: onSoundHere)
                        .disabled(!sound.isEnabled)
                        .accessibilityHint(sound.accessibilityHint)
                }
                if let figures = state.pictureFigures {
                    Text(figures)
                        .dishFont(.monoDetail, tabular: true)
                }
                Divider()
                Button(state.fullScreenTitle, action: onToggleFullScreen)
                if state.canCloseApp {
                    Divider()
                    Button(state.closeAppTitle, role: .destructive, action: onCloseApp)
                }
                Divider()
                Button(state.stopTitle, action: onStop)
            } label: {
                Image(systemName: "ellipsis.circle")
                    .dishFont(.body)
                    .foregroundColor(DishTheme.onSurface)
                    .frame(width: DishSize.target, height: DishSize.target)
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
        }
        .padding(.leading, DishSpace.s6)
        .padding(.trailing, DishSpace.s2)
        .frame(height: DishSize.playPillHeight)
        .background(
            RoundedRectangle(cornerRadius: DishSize.playPillRadius, style: .continuous)
                .fill(DishTheme.surfaceFloating)
        )
        .overlay(
            RoundedRectangle(cornerRadius: DishSize.playPillRadius, style: .continuous)
                .strokeBorder(DishTheme.outlineStrong, lineWidth: DishSize.hairline)
        )
        .shadow(
            color: DishShadow.floating.color,
            radius: DishShadow.floating.radius,
            x: DishShadow.floating.x,
            y: DishShadow.floating.y
        )
        .onHover(perform: onHoverChange)
    }

    @ViewBuilder
    private func statusMark(_ mark: PlayStatusMarkVisual) -> some View {
        switch mark {
        case let .dot(color):
            Circle()
                .fill(color)
                .frame(width: DishSize.statusDot, height: DishSize.statusDot)
        case let .ring(color):
            Circle()
                .strokeBorder(color, lineWidth: DishSize.selectedStroke)
                .frame(width: DishSize.statusDot, height: DishSize.statusDot)
        case .spinner:
            DishSpinner(size: DishSize.buttonSpinner)
        case let .triangle(color):
            Image(systemName: "exclamationmark.triangle.fill")
                .dishFont(.caption)
                .foregroundColor(color)
        case let .cross(color):
            Image(systemName: "xmark.circle.fill")
                .dishFont(.caption)
                .foregroundColor(color)
        }
    }
}
