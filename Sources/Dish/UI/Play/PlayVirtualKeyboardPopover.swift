// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishTokens
import SwiftUI

/// Compact non-sheet on-screen Virtual Keyboard popover for controller-only
/// Desktop Mode typing, UAC prompts, and launcher logins (D-99 / M-10).
struct PlayVirtualKeyboardPopover: View {

    let onSendKey: (UInt16, HidModifierMask) -> Void
    let onSendSpecialChord: (SpecialKeyChord) -> Void

    @State private var stickyModifiers: HidModifierMask = []
    @State private var showingFunctionKeys = false

    private let words = L10n.app

    private var visual: PlayVirtualKeyboardVisual {
        playVirtualKeyboardVisual(
            activeModifiers: stickyModifiers,
            showingFunctionKeys: showingFunctionKeys,
            words: words
        )
    }

    var body: some View {
        let current = visual
        VStack(alignment: .leading, spacing: DishSpace.s3) {
            headerRow(current)
            modifierStrip(current)
            keyGrid(current)
            bottomRow(current)
        }
        .padding(DishSpace.s5)
        .frame(minWidth: DishSize.welcomeColumn)
    }

    private func headerRow(_ current: PlayVirtualKeyboardVisual) -> some View {
        HStack(spacing: DishSpace.s3) {
            Text(current.title)
                .dishFont(.heading)
                .foregroundColor(DishTheme.onSurface)
            Spacer(minLength: DishSpace.s2)
            Button(current.altTabLabel) {
                onSendSpecialChord(.altTab)
            }
            .buttonStyle(.bordered)
            .buttonBorderShape(.roundedRectangle(radius: DishSize.controlRadius))
            .controlSize(.small)

            Button(current.modeToggleLabel) {
                showingFunctionKeys.toggle()
            }
            .buttonStyle(.bordered)
            .buttonBorderShape(.roundedRectangle(radius: DishSize.controlRadius))
            .controlSize(.small)
        }
    }

    private func modifierStrip(_ current: PlayVirtualKeyboardVisual) -> some View {
        FlowLayout(spacing: DishSpace.s2) {
            ForEach(current.quickActions) { key in
                keyButton(key)
            }
            ForEach(current.modifiers) { mod in
                Button(mod.label) {
                    toggleModifier(mod.mask)
                }
                .buttonStyle(.bordered)
                .tint(mod.tint)
                .buttonBorderShape(.roundedRectangle(radius: DishSize.controlRadius))
                .controlSize(.small)
            }
        }
    }

    private func keyGrid(_ current: PlayVirtualKeyboardVisual) -> some View {
        VStack(alignment: .leading, spacing: DishSpace.s2) {
            ForEach(Array(current.rows.enumerated()), id: \.offset) { _, row in
                HStack(spacing: DishSpace.s1) {
                    ForEach(row) { key in
                        keyButton(key)
                    }
                }
            }
        }
    }

    private func bottomRow(_ current: PlayVirtualKeyboardVisual) -> some View {
        HStack(spacing: DishSpace.s1) {
            ForEach(current.bottomRow) { key in
                keyButton(key)
            }
        }
    }

    private func keyButton(_ key: VirtualKeyboardKey) -> some View {
        Button {
            onSendKey(key.hidUsage, stickyModifiers)
            stickyModifiers = []
        } label: {
            Text(key.label)
                .dishFont(.monoDetail)
                .frame(minWidth: virtualKeyboardKeyMinWidth(isWide: key.isWide))
        }
        .buttonStyle(.bordered)
        .buttonBorderShape(.roundedRectangle(radius: DishSize.controlRadius))
        .controlSize(.small)
    }

    private func toggleModifier(_ mask: HidModifierMask) {
        if stickyModifiers.contains(mask) {
            stickyModifiers.remove(mask)
        } else {
            stickyModifiers.insert(mask)
        }
    }
}
