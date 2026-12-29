// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishEngine
import DishTokens
import SwiftUI

/// Non-sheet Protocol 8 Multi-Stream join prompt surfaced when starting a stream
/// on a PC that already has an active viewer (D-106).
struct MultiStreamJoinPopover: View {

    let prompt: MultiStreamJoinPrompt
    let onWatchTogether: () -> Void
    let onOwnVirtualScreen: () -> Void
    var onStartPhysicalScreen: (String) -> Void = { _ in }
    let onTakeOver: () -> Void
    let onCancel: () -> Void

    private let words = L10n.app

    private var visual: MultiStreamJoinVisual {
        multiStreamJoinVisual(prompt: prompt, words: words)
    }

    var body: some View {
        let current = visual
        VStack(alignment: .leading, spacing: DishSpace.s4) {
            VStack(alignment: .leading, spacing: DishSpace.s1) {
                Text(current.title)
                    .dishFont(.heading)
                    .foregroundColor(DishTheme.onSurface)
                Text(current.subtitle)
                    .dishFont(.detail)
                    .foregroundColor(DishTheme.muted)
            }

            VStack(alignment: .leading, spacing: DishSpace.s2) {
                Button(action: onWatchTogether) {
                    choiceLabel(
                        title: current.watchTogetherTitle,
                        detail: current.watchTogetherDetail,
                        symbol: "person.2.fill"
                    )
                }
                .buttonStyle(.borderedProminent)
                .tint(DishTheme.primary)
                .buttonBorderShape(.roundedRectangle(radius: DishSize.controlRadius))

                if let note = current.gamepadNote {
                    Text(note)
                        .dishFont(.caption)
                        .foregroundColor(DishTheme.muted)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            VStack(alignment: .leading, spacing: DishSpace.s2) {
                Button(action: onOwnVirtualScreen) {
                    choiceLabel(
                        title: current.ownVirtualTitle,
                        detail: current.ownVirtualDetail,
                        symbol: "display.2"
                    )
                }
                .buttonStyle(.bordered)
                .buttonBorderShape(.roundedRectangle(radius: DishSize.controlRadius))
                .disabled(!current.canCreateVirtual)

                if let reason = current.virtualUnavailableNote {
                    Text(reason)
                        .dishFont(.caption)
                        .foregroundColor(DishTheme.muted)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let focusNote = current.windowsFocusNote {
                    Text(focusNote)
                        .dishFont(.caption)
                        .foregroundColor(DishTheme.muted)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            ForEach(current.unusedPhysicalOptions) { display in
                Button {
                    onStartPhysicalScreen(display.id)
                } label: {
                    choiceLabel(
                        title: display.title,
                        detail: display.detail,
                        symbol: "display"
                    )
                }
                .buttonStyle(.bordered)
                .buttonBorderShape(.roundedRectangle(radius: DishSize.controlRadius))
            }

            HStack(spacing: DishSpace.s3) {
                if current.canTakeOver {
                    Button(current.takeOverTitle, role: .destructive, action: onTakeOver)
                        .buttonStyle(.bordered)
                        .buttonBorderShape(.roundedRectangle(radius: DishSize.controlRadius))
                }
                Spacer(minLength: 0)
                Button(current.cancelTitle, role: .cancel, action: onCancel)
                    .buttonStyle(.bordered)
                    .buttonBorderShape(.roundedRectangle(radius: DishSize.controlRadius))
            }
        }
        .padding(DishSpace.s6)
        .frame(width: DishSize.overlayWidth)
        .background(
            RoundedRectangle(cornerRadius: DishSize.floatingRadius, style: .continuous)
                .fill(DishTheme.surfaceFloating)
        )
        .overlay(
            RoundedRectangle(cornerRadius: DishSize.floatingRadius, style: .continuous)
                .strokeBorder(DishTheme.outlineStrong, lineWidth: DishSize.hairline)
        )
        .shadow(
            color: DishShadow.floating.color,
            radius: DishShadow.floating.radius,
            x: DishShadow.floating.x,
            y: DishShadow.floating.y
        )
    }

    private func choiceLabel(title: String, detail: String, symbol: String) -> some View {
        HStack(alignment: .top, spacing: DishSpace.s3) {
            Image(systemName: symbol)
                .dishFont(.body)
            VStack(alignment: .leading, spacing: DishSpace.s1) {
                Text(title)
                    .dishFont(.body)
                Text(detail)
                    .dishFont(.caption)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, DishSpace.s1)
    }
}
