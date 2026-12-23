// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishTokens
import SwiftUI

/// Trailing battery column visual shared by Binding and Controller cards.
struct CardBatteryVisual: Equatable {
    let label: String
    let symbol: String
    let tone: Color
}

/// Worst-first status mark vocabulary from `binding-card.json` and `controller-card.json`.
enum CardStatusMark: Equatable {
    case cross
    case triangle
    case ringPrimary
    case ring
    case spinner
    case dot
}

/// Renders one card status mark using design tokens only (no raw fonts or sizes).
struct CardStatusMarkView: View {
    let mark: CardStatusMark
    let tone: Color

    @Environment(\.dishTextSize) private var textSize

    private var isLarge: Bool {
        textSize == .large
    }

    private var markSize: CGFloat {
        isLarge ? DishSize.cardStatusMarkLarge : DishSize.cardStatusMarkDefault
    }

    private var dotSize: CGFloat {
        isLarge ? DishSize.cardDotLarge : DishSize.statusDot
    }

    var body: some View {
        switch mark {
        case .cross:
            Image(systemName: "xmark.circle.fill")
                .resizable()
                .scaledToFit()
                .foregroundColor(tone)
                .frame(width: markSize, height: markSize)
        case .triangle:
            Image(systemName: "exclamationmark.triangle.fill")
                .resizable()
                .scaledToFit()
                .foregroundColor(tone)
                .frame(width: markSize, height: markSize)
        case .ringPrimary, .ring:
            Circle()
                .stroke(tone, lineWidth: DishSize.selectedStroke)
                .frame(width: dotSize, height: dotSize)
        case .spinner:
            DishSpinner(size: markSize)
        case .dot:
            Circle()
                .fill(tone)
                .frame(width: dotSize, height: dotSize)
        }
    }
}

/// Visual inputs for a 340 pt Mac Binding card (`B1`–`B29`, D-89).
struct BindingTileVisual: Equatable {
    let name: String
    let routeDetail: String
    let battery: CardBatteryVisual?
    let statusMark: CardStatusMark
    let statusText: String
    let statusTone: Color
    let emulateLabel: String
    let emulateValue: String
    let emulateTone: Color
    let features: BindingFeatures
    let slotLabel: String
    let slotValue: String
    let slotTone: Color
    let ratesLabel: String
    let isLive: Bool
    let editBindingLabel: String
    let accessibilitySummary: String
}

/// 340 pt deterministic Mac Binding content tile (218 pt Default / 250 pt Large, D-89).
struct HomeBindingCard<RatesContent: View>: View {

    let visual: BindingTileVisual
    let buttonsFocusable: Bool
    let onOpen: () -> Void
    @ViewBuilder let ratesContent: () -> RatesContent

    @Environment(\.dishTextSize) private var textSize

    private var isLarge: Bool {
        textSize == .large
    }

    private var cardHeight: CGFloat {
        isLarge ? DishSize.bindingCardHeightLarge : DishSize.bindingCardHeightDefault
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

    private var actionButtonHeight: CGFloat {
        isLarge ? DishSize.cardTargetLarge : DishSize.cardActionButtonDefault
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
        .frame(width: DishSize.desktopCardWidth, height: cardHeight, alignment: .topLeading)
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
                    .foregroundColor(visual.isLive ? DishTheme.brandGlyph : DishTheme.muted)
            }
            .frame(width: tileSize, height: tileSize)

            VStack(alignment: .leading, spacing: DishSpace.s1) {
                Text(visual.name)
                    .dishFont(.title3)
                    .foregroundColor(visual.emulateTone)
                    .lineLimit(1)
                    .help(visual.name)
                HStack(spacing: DishSpace.s2) {
                    Text(visual.routeDetail)
                        .dishFont(.caption)
                        .foregroundColor(DishTheme.muted)
                        .lineLimit(1)
                        .help(visual.routeDetail)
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
        }
        .frame(minHeight: targetHeight)
    }

    private var facts: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: DishSpace.s4) {
                factLabel(visual.emulateLabel)
                Text(visual.emulateValue)
                    .dishFont(.detail)
                    .foregroundColor(visual.emulateTone)
                    .lineLimit(1)
                    .help(visual.emulateValue)
                Spacer(minLength: 0)
                HStack(spacing: DishSpace.s2) {
                    Text(visual.slotLabel).dishFont(.caption).foregroundColor(DishTheme.muted)
                    Text(visual.slotValue).dishFont(.detail, tabular: true).foregroundColor(visual.slotTone)
                }
                .fixedSize()
            }
            .frame(height: factHeight)
            direction(visual.features.sent)
            direction(visual.features.received)
            ratesRow
        }
    }

    private func factLabel(_ text: String) -> some View {
        Text(text)
            .dishFont(.caption)
            .foregroundColor(DishTheme.muted)
            .frame(width: labelCol, alignment: .leading)
            .lineLimit(1)
            .help(text)
    }

    private func direction(_ row: BindingFeatureRow) -> some View {
        HStack(spacing: DishSpace.s4) {
            factLabel(row.title).accessibilityHidden(true)
            BindingGlyphStrip(row: row)
                .dishFont(.detail)
                .foregroundColor(visual.emulateTone)
                .help(row.spoken)
            Spacer(minLength: 0)
        }
        .frame(height: factHeight)
    }

    private var ratesRow: some View {
        HStack(spacing: DishSpace.s4) {
            factLabel(visual.ratesLabel)
            ratesContent()
            Spacer(minLength: 0)
        }
        .frame(minHeight: factHeight)
    }

    private var actionBar: some View {
        Button(action: onOpen) {
            Label(visual.editBindingLabel, systemImage: "slider.horizontal.3")
                .lineLimit(1)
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

/// Pure Kit rates value for `HomeBindingCard` (mono tabular live rate or muted `Paused`).
struct HomeBindingRatesValue: View {
    let reading: BindingCardReadout

    var body: some View {
        Group {
            if reading.items.isEmpty {
                Text(reading.text).dishFont(.detail)
            } else {
                ViewThatFits(in: .horizontal) {
                    values.dishFont(.monoDetail, tabular: true)
                    values.dishFont(.caption, tabular: true)
                }
            }
        }
        .foregroundColor(reading.isLive ? DishTheme.onSurface : DishTheme.muted)
        .lineLimit(1)
        .help(reading.help)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(reading.help))
    }

    private var values: some View {
        HStack(spacing: DishSpace.s4) {
            ForEach(reading.items) { item in
                HStack(spacing: DishSpace.s2) {
                    if let symbol = item.symbol {
                        Image(systemName: symbol)
                    }
                    Text(item.value)
                }
            }
        }
    }
}

/// Empty Binding card (`B0`, D-88): fixed 340 × 218 / 250 desktop box.
struct HomeEmptyBindingCard: View {
    let title: String
    let hint: String
    let actionLabel: String
    let action: () -> Void

    @Environment(\.dishTextSize) private var textSize

    private var isLarge: Bool {
        textSize == .large
    }

    private var cardHeight: CGFloat {
        isLarge ? DishSize.bindingCardHeightLarge : DishSize.bindingCardHeightDefault
    }

    private var targetHeight: CGFloat {
        isLarge ? DishSize.cardTargetLarge : DishSize.target
    }

    var body: some View {
        MinHeightBox(minHeight: cardHeight) {
            VStack(spacing: DishSpace.s4) {
                Spacer(minLength: 0)
                Image(systemName: "link")
                    .dishFont(.tileGlyph)
                    .foregroundColor(DishTheme.brandGlyph)
                VStack(spacing: DishSpace.s1) {
                    Text(title)
                        .dishFont(.title3)
                        .foregroundColor(DishTheme.onSurface)
                    Text(hint)
                        .dishFont(.detail)
                        .foregroundColor(DishTheme.muted)
                        .multilineTextAlignment(.center)
                        .lineLimit(2)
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
