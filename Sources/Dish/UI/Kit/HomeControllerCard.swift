// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishTokens
import SwiftUI

/// Visual inputs for a 340 pt hardware-focused Mac Controller card (`C1`–`C15`, D-88).
struct ControllerTileVisual: Equatable {
    struct SupportGlyph: Equatable, Identifiable {
        let id: String
        let symbol: String
        let label: String
    }

    struct ActionVisual: Equatable {
        let title: String
        let symbol: String
        let prominent: Bool
    }

    let name: String
    let connectionDetail: String
    let battery: CardBatteryVisual?
    let statusMark: CardStatusMark
    let statusText: String
    let statusTone: Color
    let fixLabel: String?
    let supportsLabel: String
    let supportsGlyphs: [SupportGlyph]
    let supportsFallback: String
    let supportsAccessibility: String
    let bindingLabel: String
    let bindingText: String
    let bindingTone: Color
    let bindingHasDot: Bool
    let action: ActionVisual?
    let accessibilitySummary: String
}

/// 340 pt deterministic Mac Controller content tile (178 pt Default / 202 pt Large, D-88).
struct HomeControllerCard: View {

    let visual: ControllerTileVisual
    let buttonsFocusable: Bool
    let onOpen: () -> Void
    let onFix: () -> Void
    let onAction: () -> Void

    @Environment(\.dishTextSize) private var textSize

    private var isLarge: Bool {
        textSize == .large
    }

    private var cardHeight: CGFloat {
        isLarge ? DishSize.controllerCardHeightLarge : DishSize.controllerCardHeightDefault
    }

    private var tileSize: CGFloat {
        isLarge ? DishSize.cardTileLarge : DishSize.cardTileDefault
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

    private var fixButtonHeight: CGFloat {
        isLarge ? DishSize.cardFixButtonLarge : DishSize.cardFixButtonDefault
    }

    private var actionButtonHeight: CGFloat {
        isLarge ? DishSize.cardTargetLarge : DishSize.cardActionButtonDefault
    }

    private var dotSize: CGFloat {
        isLarge ? DishSize.cardDotLarge : DishSize.statusDot
    }

    private var supportsGlyphSize: CGFloat {
        isLarge ? DishSize.cardSupportsGlyphLarge : DishSize.cardSupportsGlyphDefault
    }

    private var batteryCol: CGFloat {
        isLarge ? DishSize.cardBatteryColLarge : DishSize.cardBatteryColDefault
    }

    var body: some View {
        MinHeightBox(minHeight: cardHeight) {
            VStack(alignment: .leading, spacing: 0) {
                header
                Spacer(minLength: DishSpace.s4)
                statusLine
                facts
                Spacer(minLength: DishSpace.s4)
                actionBar
            }
            .padding(.top, DishSpace.s6)
            .padding(.horizontal, DishSpace.s6)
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
    }

    private var header: some View {
        HStack(alignment: .center, spacing: DishSpace.s5) {
            ZStack {
                RoundedRectangle(cornerRadius: DishSize.tileRadius, style: .continuous)
                    .fill(DishTheme.surfaceDim)
                Image(systemName: "gamecontroller.fill")
                    .dishFont(.tileGlyph)
                    .foregroundColor(DishTheme.brandGlyph)
            }
            .frame(width: tileSize, height: tileSize)

            VStack(alignment: .leading, spacing: DishSpace.s1) {
                Text(visual.name)
                    .dishFont(.title3)
                    .foregroundColor(DishTheme.onSurface)
                    .lineLimit(1)
                    .help(visual.name)
                HStack(spacing: DishSpace.s2) {
                    Text(visual.connectionDetail)
                        .dishFont(.caption)
                        .foregroundColor(DishTheme.muted)
                        .lineLimit(1)
                    Spacer(minLength: DishSpace.s2)
                    if let battery = visual.battery {
                        HStack(spacing: DishSpace.s2) {
                            Text(battery.label)
                                .dishFont(.caption, tabular: true)
                                .foregroundColor(battery.tone)
                            Image(systemName: battery.symbol)
                                .dishFont(.caption)
                                .foregroundColor(battery.tone)
                        }
                        .frame(minWidth: batteryCol, alignment: .trailing)
                    }
                }
            }
        }
    }

    private var statusLine: some View {
        HStack(spacing: DishSpace.s3) {
            CardStatusMarkView(mark: visual.statusMark, tone: visual.statusTone)
            Text(visual.statusText)
                .dishFont(.body)
                .foregroundColor(visual.statusTone)
                .lineLimit(1)
            Spacer(minLength: DishSpace.s2)
            if let fix = visual.fixLabel {
                Button(action: onFix) {
                    Text(fix)
                        .dishFont(.detail)
                        .lineLimit(1)
                        .frame(minHeight: fixButtonHeight)
                }
                .buttonStyle(.bordered)
                .buttonBorderShape(.roundedRectangle(radius: DishSize.tileRadius))
                .controlSize(isLarge ? .regular : .small)
                .frame(minHeight: targetHeight)
                .contentShape(Rectangle())
                .focusable(buttonsFocusable)
            }
        }
        .frame(minHeight: targetHeight)
    }

    private var facts: some View {
        VStack(alignment: .leading, spacing: 0) {
            supportsRow
            bindingRow
        }
    }

    private var supportsRow: some View {
        HStack(spacing: DishSpace.s4) {
            Text(visual.supportsLabel)
                .dishFont(.caption)
                .foregroundColor(DishTheme.muted)
                .frame(width: labelCol, alignment: .leading)
                .lineLimit(1)
            if visual.supportsGlyphs.isEmpty {
                Text(visual.supportsFallback)
                    .dishFont(.detail)
                    .foregroundColor(DishTheme.muted)
                    .lineLimit(1)
            } else {
                HStack(spacing: DishSpace.s3) {
                    ForEach(visual.supportsGlyphs) { glyph in
                        Image(systemName: glyph.symbol)
                            .resizable()
                            .scaledToFit()
                            .foregroundColor(DishTheme.muted)
                            .frame(width: supportsGlyphSize, height: supportsGlyphSize)
                            .help(glyph.label)
                    }
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(visual.supportsAccessibility)
            }
            Spacer(minLength: 0)
        }
        .frame(minHeight: factHeight)
    }

    private var bindingRow: some View {
        HStack(spacing: DishSpace.s4) {
            Text(visual.bindingLabel)
                .dishFont(.caption)
                .foregroundColor(DishTheme.muted)
                .frame(width: labelCol, alignment: .leading)
                .lineLimit(1)
            HStack(spacing: DishSpace.s3) {
                if visual.bindingHasDot {
                    Circle()
                        .fill(DishTheme.success)
                        .frame(width: dotSize, height: dotSize)
                }
                Text(visual.bindingText)
                    .dishFont(.detail)
                    .foregroundColor(visual.bindingTone)
                    .lineLimit(1)
                    .help(visual.bindingText)
            }
            Spacer(minLength: 0)
        }
        .frame(minHeight: factHeight)
    }

    private var actionBar: some View {
        HStack(spacing: DishSpace.s4) {
            if let action = visual.action {
                if action.prominent {
                    Button(action: onAction) {
                        HStack(spacing: DishSpace.s3) {
                            Image(systemName: action.symbol)
                            Text(action.title)
                                .lineLimit(1)
                        }
                        .foregroundColor(DishTheme.onPrimary)
                        .frame(maxWidth: .infinity, minHeight: actionButtonHeight)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(DishTheme.primary)
                    .buttonBorderShape(.roundedRectangle(radius: DishSize.tileRadius))
                    .controlSize(isLarge ? .extraLarge : .large)
                    .frame(minHeight: targetHeight)
                    .contentShape(Rectangle())
                    .focusable(buttonsFocusable)
                } else {
                    Button(action: onAction) {
                        HStack(spacing: DishSpace.s3) {
                            Image(systemName: action.symbol)
                            Text(action.title)
                                .lineLimit(1)
                        }
                        .frame(maxWidth: .infinity, minHeight: actionButtonHeight)
                    }
                    .buttonStyle(.bordered)
                    .buttonBorderShape(.roundedRectangle(radius: DishSize.tileRadius))
                    .controlSize(isLarge ? .extraLarge : .large)
                    .frame(minHeight: targetHeight)
                    .contentShape(Rectangle())
                    .focusable(buttonsFocusable)
                }
            }
        }
        .frame(minHeight: targetHeight)
    }
}

/// Empty controller card (`C0`, D-88): matching fixed height (178 / 202), not focusable.
struct HomeEmptyControllerCard: View {
    let title: String
    let hint: String
    let actionLabel: String
    let action: () -> Void

    @Environment(\.dishTextSize) private var textSize

    private var isLarge: Bool {
        textSize == .large
    }

    private var cardHeight: CGFloat {
        isLarge ? DishSize.controllerCardHeightLarge : DishSize.controllerCardHeightDefault
    }

    private var targetHeight: CGFloat {
        isLarge ? DishSize.cardTargetLarge : DishSize.target
    }

    var body: some View {
        MinHeightBox(minHeight: cardHeight) {
            VStack(spacing: DishSpace.s4) {
                Spacer(minLength: 0)
                Image(systemName: "gamecontroller.fill")
                    .dishFont(.tileGlyph)
                    .foregroundColor(DishTheme.brandGlyph)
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
            .padding(.top, DishSpace.s6)
            .padding(.horizontal, DishSpace.s6)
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
