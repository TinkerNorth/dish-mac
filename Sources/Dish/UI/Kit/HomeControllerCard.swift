// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishTokens
import SwiftUI

/// Visual inputs for a 340 pt Mac controller card (C1–C31, mac.md).
struct ControllerTileVisual: Equatable {
    struct Battery: Equatable {
        let label: String
        let symbol: String
        let tone: Color
    }

    struct ButtonVisual: Equatable {
        let title: String
        let symbol: String
        let prominent: Bool
    }

    let name: String
    let connectionDetail: String
    let battery: Battery?
    let statusText: String
    let statusTone: Color
    let fixLabel: String?
    let sendsToLabel: String
    let sendsToValue: String
    let sendsToTone: Color
    let emulateLabel: String
    let emulateValue: String
    let emulateTone: Color
    let ratesLabel: String
    let padRate: String
    let padRateHelp: String
    let motionRate: String?
    let motionRateHelp: String
    let keyAction: ButtonVisual?
    let configureLabel: String
    let showsConfigure: Bool
    let accessibilitySummary: String
}

/// 340 pt deterministic Mac controller content tile (minHeight 198 pt Default / 224 pt Large).
struct HomeControllerCard<RatesContent: View>: View {

    let visual: ControllerTileVisual
    let buttonsFocusable: Bool
    let onOpen: () -> Void
    let onFix: () -> Void
    let onKeyAction: () -> Void
    let onConfigure: () -> Void
    @ViewBuilder let ratesContent: (CGFloat) -> RatesContent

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

    private var dotSize: CGFloat {
        isLarge ? DishSize.cardDotLarge : DishSize.statusDot
    }

    private var batteryCol: CGFloat {
        isLarge ? DishSize.cardBatteryColLarge : DishSize.cardBatteryColDefault
    }

    private var iconBtnWidth: CGFloat {
        isLarge ? DishSize.cardIconButtonLarge : DishSize.cardIconButtonDefault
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
            Circle()
                .fill(visual.statusTone)
                .frame(width: dotSize, height: dotSize)
            Text(visual.statusText)
                .dishFont(.body)
                .foregroundColor(visual.statusTone)
                .lineLimit(1)
            Spacer(minLength: DishSpace.s2)
            if let fix = visual.fixLabel {
                Button(action: onFix) {
                    Text(fix)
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
        .frame(minHeight: targetHeight)
    }

    private var facts: some View {
        VStack(alignment: .leading, spacing: 0) {
            factRow(label: visual.sendsToLabel, value: visual.sendsToValue, tone: visual.sendsToTone)
            factRow(label: visual.emulateLabel, value: visual.emulateValue, tone: visual.emulateTone)
            ratesRow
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
                .dishFont(.detail)
                .foregroundColor(tone)
                .lineLimit(1)
                .help(value)
            Spacer(minLength: 0)
        }
        .frame(minHeight: factHeight)
    }

    private var ratesRow: some View {
        HStack(spacing: DishSpace.s4) {
            Text(visual.ratesLabel)
                .dishFont(.caption)
                .foregroundColor(DishTheme.muted)
                .frame(width: labelCol, alignment: .leading)
                .lineLimit(1)
            ratesContent(labelCol)
            Spacer(minLength: 0)
        }
        .frame(minHeight: factHeight)
    }

    private var actionBar: some View {
        HStack(spacing: DishSpace.s4) {
            if let action = visual.keyAction {
                Button(action: onKeyAction) {
                    HStack(spacing: DishSpace.s3) {
                        Image(systemName: action.symbol)
                        Text(action.title)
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
                .focusable(buttonsFocusable)

                if visual.showsConfigure {
                    Button(action: onConfigure) {
                        Image(systemName: "slider.horizontal.3")
                    }
                    .buttonStyle(.bordered)
                    .buttonBorderShape(.roundedRectangle(radius: DishSize.tileRadius))
                    .controlSize(isLarge ? .extraLarge : .large)
                    .frame(width: iconBtnWidth)
                    .frame(minHeight: targetHeight)
                    .contentShape(Rectangle())
                    .help(visual.configureLabel)
                    .accessibilityLabel(visual.configureLabel)
                    .focusable(buttonsFocusable)
                }
            } else if visual.showsConfigure {
                Button(action: onConfigure) {
                    HStack(spacing: DishSpace.s3) {
                        Image(systemName: "slider.horizontal.3")
                        Text(visual.configureLabel)
                            .lineLimit(1)
                    }
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .buttonBorderShape(.roundedRectangle(radius: DishSize.tileRadius))
                .controlSize(isLarge ? .extraLarge : .large)
                .frame(minHeight: targetHeight)
                .contentShape(Rectangle())
                .focusable(buttonsFocusable)
            }
        }
        .frame(minHeight: targetHeight)
    }
}

extension HomeControllerCard where RatesContent == HomeControllerRatesRow {
    init(
        visual: ControllerTileVisual,
        buttonsFocusable: Bool,
        onOpen: @escaping () -> Void,
        onFix: @escaping () -> Void,
        onKeyAction: @escaping () -> Void,
        onConfigure: @escaping () -> Void
    ) {
        self.visual = visual
        self.buttonsFocusable = buttonsFocusable
        self.onOpen = onOpen
        self.onFix = onFix
        self.onKeyAction = onKeyAction
        self.onConfigure = onConfigure
        ratesContent = { colWidth in
            HomeControllerRatesRow(
                padRate: visual.padRate,
                motionRate: visual.motionRate,
                padRateHelp: visual.padRateHelp,
                motionRateHelp: visual.motionRateHelp,
                columnWidth: colWidth
            )
        }
    }
}

/// Pure Kit rate badges for `HomeControllerCard`, also driven by `HomeControllerRatesLeaf` (D-82).
struct HomeControllerRatesRow: View {
    let padRate: String
    let motionRate: String?
    let padRateHelp: String
    let motionRateHelp: String
    let columnWidth: CGFloat

    var body: some View {
        HStack(spacing: DishSpace.s2) {
            Image(systemName: "gamecontroller")
                .dishFont(.caption)
                .foregroundColor(DishTheme.muted)
            Text(padRate)
                .dishFont(.monoDetail, tabular: true)
                .foregroundColor(DishTheme.onSurface)
                .lineLimit(1)
        }
        .help(padRateHelp)
        .accessibilityLabel(padRateHelp.isEmpty ? padRate : "\(padRateHelp), \(padRate)")
        .frame(minWidth: columnWidth, alignment: .leading)
        if let motionRate {
            HStack(spacing: DishSpace.s2) {
                Image(systemName: "gyroscope")
                    .dishFont(.caption)
                    .foregroundColor(DishTheme.muted)
                Text(motionRate)
                    .dishFont(.monoDetail, tabular: true)
                    .foregroundColor(DishTheme.onSurface)
                    .lineLimit(1)
            }
            .help(motionRateHelp)
            .accessibilityLabel(motionRateHelp.isEmpty ? motionRate : "\(motionRateHelp), \(motionRate)")
            .frame(minWidth: columnWidth, alignment: .leading)
        }
    }
}

/// Empty controller card (C0, mac.md): matching minimum box height, not focusable.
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
