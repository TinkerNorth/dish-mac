// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishTokens
import SwiftUI

/// Adaptive slot occupancy meter (D-75):
/// - `maxSlots <= 4`: segmented rounded pips (yours in primary, elsewhere in mutedStrong, free in surfaceDim).
/// - `5 <= maxSlots <= 16`: continuous pill track with proportional segments for yours and elsewhere.
struct SlotMeterView: View {
    let yours: Int
    let elsewhere: Int
    let maxSlots: Int
    let accessibilityText: String

    private var safeMax: Int {
        max(1, maxSlots)
    }

    private var clampedYours: Int {
        min(max(0, yours), safeMax)
    }

    private var clampedElsewhere: Int {
        min(max(0, elsewhere), max(0, safeMax - clampedYours))
    }

    var body: some View {
        Group {
            if safeMax <= 4 {
                segmentedPips
            } else {
                proportionalBar
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityText)
    }

    private var segmentedPips: some View {
        HStack(spacing: DishSpace.s1) {
            ForEach(0 ..< safeMax, id: \.self) { index in
                RoundedRectangle(cornerRadius: DishRadius.bar, style: .continuous)
                    .fill(pipFill(for: index))
                    .overlay(
                        RoundedRectangle(cornerRadius: DishRadius.bar, style: .continuous)
                            .stroke(pipStroke(for: index), lineWidth: DishSize.hairline)
                    )
                    .frame(maxWidth: .infinity)
                    .frame(height: DishSize.slotMeterHeight)
            }
        }
    }

    private var proportionalBar: some View {
        GeometryReader { geo in
            let totalWidth = geo.size.width
            let yoursWidth = totalWidth * CGFloat(clampedYours) / CGFloat(safeMax)
            let elsewhereWidth = totalWidth * CGFloat(clampedElsewhere) / CGFloat(safeMax)
            ZStack(alignment: .leading) {
                Capsule(style: .continuous)
                    .fill(DishTheme.surfaceDim)
                    .overlay(Capsule(style: .continuous).stroke(DishTheme.outline, lineWidth: DishSize.hairline))
                HStack(spacing: 0) {
                    if clampedYours > 0 {
                        Rectangle().fill(DishTheme.primary).frame(width: yoursWidth)
                    }
                    if clampedElsewhere > 0 {
                        Rectangle().fill(DishTheme.mutedStrong).frame(width: elsewhereWidth)
                    }
                }
                .clipShape(Capsule(style: .continuous))
            }
        }
        .frame(height: DishSize.slotMeterHeight)
    }

    private func pipFill(for index: Int) -> Color {
        if index < clampedYours {
            return DishTheme.primary
        }
        if index < clampedYours + clampedElsewhere {
            return DishTheme.mutedStrong
        }
        return DishTheme.surfaceDim
    }

    private func pipStroke(for index: Int) -> Color {
        index < clampedYours + clampedElsewhere ? .clear : DishTheme.outline
    }
}
