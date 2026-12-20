// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishTokens
import SwiftUI

/// Visual inputs for a 340 pt Mac PC card (P1–P29, mac.md).
struct PcTileVisual: Equatable {
    struct ActionVisual: Equatable {
        let title: String
        let prominent: Bool
    }

    let name: String
    let kindLabel: String
    let address: String
    let isMoonlight: Bool
    let statusText: String
    let statusTone: Color
    let action: ActionVisual?
    let slotsLabel: String
    let slotsValue: String
    let slotsTone: Color
    let sessionLabel: String
    let sessionValue: String
    let sessionTone: Color
    let accessibilitySummary: String
}

/// 340 pt deterministic Mac PC content tile (minHeight 138 pt Default / 156 pt Large).
struct HomePcCard<SessionValue: View>: View {

    let visual: PcTileVisual
    let buttonsFocusable: Bool
    let onOpen: () -> Void
    let onAction: () -> Void
    @ViewBuilder let sessionValueContent: () -> SessionValue

    @Environment(\.dishTextSize) private var textSize

    private var isLarge: Bool {
        textSize == .large
    }

    private var cardHeight: CGFloat {
        isLarge ? DishSize.pcCardHeightLarge : DishSize.pcCardHeightDefault
    }

    private var tileSize: CGFloat {
        isLarge ? DishSize.cardTileLarge : DishSize.cardTileDefault
    }

    private var tileGlyph: CGFloat {
        isLarge ? DishSize.cardTileGlyphLarge : DishSize.glyphMd
    }

    private var labelCol: CGFloat {
        isLarge ? DishSize.cardLabelColLarge : DishSize.cardLabelColDefault
    }

    private var factHeight: CGFloat {
        isLarge ? DishSize.cardFactRowLarge : DishSize.cardFactRowDefault
    }

    private var targetHeight: CGFloat {
        isLarge ? DishSize.cardTargetLarge : DishSize.target
    }

    private var dotSize: CGFloat {
        isLarge ? DishSize.cardDotLarge : DishSize.statusDot
    }

    var body: some View {
        MinHeightBox(minHeight: cardHeight) {
            VStack(alignment: .leading, spacing: 0) {
                header
                Spacer(minLength: DishSpace.s4)
                statusLine
                facts
            }
            .padding(.top, DishSpace.cardInset)
            .padding(.horizontal, DishSpace.cardInset)
            .padding(.bottom, DishSpace.s5)
        }
        .frame(width: DishSize.desktopCardWidth, alignment: .topLeading)
        .background {
            Button(action: onOpen) {
                Color.clear
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .buttonStyle(DishCardButtonStyle())
            .focusable(false)
            .accessibilityLabel(visual.accessibilitySummary)
        }
        .draggable(visual.address.isEmpty ? visual.name : visual.address)
    }

    private var header: some View {
        HStack(alignment: .center, spacing: DishSpace.s5) {
            ZStack {
                RoundedRectangle(cornerRadius: DishSize.tileRadius, style: .continuous)
                    .fill(DishTheme.surfaceDim)
                if visual.isMoonlight {
                    Image(systemName: "desktopcomputer")
                        .dishFont(.tileGlyph)
                        .foregroundColor(DishTheme.brandGlyph)
                } else {
                    BrandIcon(kind: .satellite, state: .default, size: tileGlyph)
                }
            }
            .frame(width: tileSize, height: tileSize)

            VStack(alignment: .leading, spacing: DishSpace.s1) {
                Text(visual.name)
                    .dishFont(.title3)
                    .foregroundColor(DishTheme.onSurface)
                    .lineLimit(1)
                    .help(visual.name)
                HStack(spacing: DishSpace.s2) {
                    Text(visual.kindLabel)
                        .dishFont(.caption)
                        .foregroundColor(DishTheme.muted)
                        .lineLimit(1)
                    if !visual.address.isEmpty {
                        Text(visual.address)
                            .dishFont(.monoDetail, tabular: true)
                            .foregroundColor(DishTheme.muted)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .help(visual.address)
                    }
                }
            }
        }
    }

    private var statusLine: some View {
        HStack(spacing: DishSpace.s3) {
            Circle()
                .fill(visual.statusTone)
                .frame(width: dotSize, height: dotSize)
            Text(visual.statusText)
                .dishFont(.body)
                .foregroundColor(visual.statusTone)
                .lineLimit(1)
            Spacer(minLength: DishSpace.s2)
            if let action = visual.action {
                pcActionButton(action)
            }
        }
        .frame(minHeight: targetHeight)
    }

    @ViewBuilder
    private func pcActionButton(_ action: PcTileVisual.ActionVisual) -> some View {
        if action.prominent {
            Button(action: onAction) {
                Text(action.title)
                    .dishFont(.body)
                    .foregroundColor(DishTheme.onPrimary)
                    .lineLimit(1)
            }
            .buttonStyle(.borderedProminent)
            .tint(DishTheme.primary)
            .buttonBorderShape(.roundedRectangle(radius: DishSize.tileRadius))
            .controlSize(isLarge ? .large : .regular)
            .frame(minHeight: targetHeight)
            .contentShape(Rectangle())
            .focusable(buttonsFocusable)
        } else {
            Button(action: onAction) {
                Text(action.title)
                    .dishFont(.body)
                    .lineLimit(1)
            }
            .buttonStyle(.bordered)
            .buttonBorderShape(.roundedRectangle(radius: DishSize.tileRadius))
            .controlSize(isLarge ? .large : .regular)
            .frame(minHeight: targetHeight)
            .contentShape(Rectangle())
            .focusable(buttonsFocusable)
        }
    }

    private var facts: some View {
        VStack(alignment: .leading, spacing: 0) {
            factRow(label: visual.slotsLabel, value: visual.slotsValue, tone: visual.slotsTone)
            HStack(spacing: DishSpace.s4) {
                Text(visual.sessionLabel)
                    .dishFont(.caption)
                    .foregroundColor(DishTheme.muted)
                    .frame(width: labelCol, alignment: .leading)
                    .lineLimit(1)
                sessionValueContent()
                Spacer(minLength: 0)
            }
            .frame(minHeight: factHeight)
        }
    }

    private func factRow(label: String, value: String, tone: Color) -> some View {
        HStack(spacing: DishSpace.s4) {
            Text(label)
                .dishFont(.caption)
                .foregroundColor(DishTheme.muted)
                .frame(width: labelCol, alignment: .leading)
                .lineLimit(1)
            Text(value)
                .dishFont(.detail, tabular: true)
                .foregroundColor(tone)
                .lineLimit(1)
                .help(value)
            Spacer(minLength: 0)
        }
        .frame(minHeight: factHeight)
    }
}

/// Empty PC card (P0, mac.md): matching minimum box height, not focusable.
struct HomeEmptyPcCard: View {
    let title: String
    let hint: String
    let actionLabel: String
    let action: () -> Void

    @Environment(\.dishTextSize) private var textSize
    private var isLarge: Bool {
        textSize == .large
    }

    private var cardHeight: CGFloat {
        isLarge ? DishSize.pcCardHeightLarge : DishSize.pcCardHeightDefault
    }

    private var targetHeight: CGFloat {
        isLarge ? DishSize.cardTargetLarge : DishSize.target
    }

    private var glyphSize: CGFloat {
        isLarge ? DishSize.cardTileGlyphLarge : DishSize.glyphMd
    }

    var body: some View {
        MinHeightBox(minHeight: cardHeight) {
            VStack(spacing: DishSpace.s3) {
                Spacer(minLength: 0)
                BrandIcon(kind: .satellite, state: .default, size: glyphSize)
                VStack(spacing: DishSpace.s1) {
                    Text(title)
                        .dishFont(.title3)
                        .foregroundColor(DishTheme.onSurface)
                    Text(hint)
                        .dishFont(.detail)
                        .foregroundColor(DishTheme.muted)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
                Button(action: action) {
                    HStack(spacing: DishSpace.s3) {
                        Image(systemName: "plus")
                        Text(actionLabel)
                            .lineLimit(1)
                    }
                    .foregroundColor(DishTheme.onPrimary)
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .tint(DishTheme.primary)
                .buttonBorderShape(.roundedRectangle(radius: DishSize.tileRadius))
                .controlSize(isLarge ? .extraLarge : .large)
                .frame(minHeight: targetHeight)
                .contentShape(Rectangle())
            }
            .padding(.top, DishSpace.cardInset)
            .padding(.horizontal, DishSpace.cardInset)
            .padding(.bottom, DishSpace.s5)
        }
        .frame(width: DishSize.desktopCardWidth)
        .background(
            RoundedRectangle(cornerRadius: DishSize.cardRadius, style: .continuous)
                .fill(DishTheme.surface)
        )
        .overlay(
            RoundedRectangle(cornerRadius: DishSize.cardRadius, style: .continuous)
                .strokeBorder(DishTheme.cardStroke, lineWidth: DishSize.hairline)
        )
    }
}
