// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishTokens
import SwiftUI

/// A PIN as discrete cells, one digit each, rather than a letter-spaced run
/// of text a screen reader announces badly.
struct PinCells: View {
    let digits: [String]
    let stroke: Color
    let ink: Color

    @Environment(\.dishTextSize) private var textSize

    nonisolated static let cellWidth: CGFloat = 36
    nonisolated static let cellHeight: CGFloat = 44
    nonisolated static let cellWidthLarge: CGFloat = 44
    nonisolated static let cellHeightLarge: CGFloat = 52
    nonisolated static let spacing: CGFloat = 8
    private static let cornerRadius: CGFloat = 6

    nonisolated static func cellWidth(for textSize: DishTextSize) -> CGFloat {
        textSize == .large ? cellWidthLarge : cellWidth
    }

    nonisolated static func cellHeight(for textSize: DishTextSize) -> CGFloat {
        textSize == .large ? cellHeightLarge : cellHeight
    }

    /// The width of `count` cells side by side.
    nonisolated static func width(of count: Int, for textSize: DishTextSize = .default) -> CGFloat {
        let cells = CGFloat(count) * cellWidth(for: textSize)
        let gaps = CGFloat(max(count - 1, 0)) * spacing
        return cells + gaps
    }

    var body: some View {
        let width = Self.cellWidth(for: textSize)
        let height = Self.cellHeight(for: textSize)
        HStack(spacing: Self.spacing) {
            ForEach(digits.indices, id: \.self) { index in
                Text(digits[index])
                    .dishFont(.numeric)
                    .foregroundColor(ink)
                    .frame(minWidth: width, minHeight: height)
                    .background(DishTheme.surface)
                    .overlay(RoundedRectangle(cornerRadius: Self.cornerRadius).stroke(stroke, lineWidth: DishSize.hairline))
                    .clipShape(RoundedRectangle(cornerRadius: Self.cornerRadius))
            }
        }
        .accessibilityElement(children: .combine)
    }
}
