// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import SwiftUI

/// Sections in one column, or in two once the content pane reaches `breakpoint`:
/// the first `leading` sections stack on the left, the rest on the right, each
/// column as tall as its own content, bounded by `singleColumnMaxWidth` (1 column)
/// or `maxGridWidth` (2 columns) and leading-aligned inside the pane (D-80 Law 5).
struct TwoColumnLayout: Layout {

    struct Metrics: Equatable {
        let columns: Int
        let columnWidth: CGFloat
    }

    let breakpoint: CGFloat
    let leading: Int
    let spacing: CGFloat
    var singleColumnMaxWidth: CGFloat?
    var maxGridWidth: CGFloat?
    var horizontalPadding: CGFloat = 0

    /// Two columns from the content-pane breakpoint up, one below it.
    static func columnCount(width: CGFloat, breakpoint: CGFloat) -> Int {
        width >= breakpoint ? 2 : 1
    }

    /// Computes active column count and column width from the measured content pane width.
    static func metrics(
        paneWidth: CGFloat,
        breakpoint: CGFloat,
        spacing: CGFloat,
        singleColumnMaxWidth: CGFloat? = nil,
        maxGridWidth: CGFloat? = nil,
        horizontalPadding: CGFloat = 0
    ) -> Metrics {
        let count = columnCount(width: paneWidth, breakpoint: breakpoint)
        let innerWidth = max(0, paneWidth - 2 * horizontalPadding)
        if count == 1 {
            let capped = singleColumnMaxWidth.map { min(innerWidth, $0) } ?? innerWidth
            return Metrics(columns: 1, columnWidth: capped)
        }
        let capped = maxGridWidth.map { min(innerWidth, $0) } ?? innerWidth
        let width = max(0, (capped - spacing) / 2)
        return Metrics(columns: 2, columnWidth: width)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache _: inout Void) -> CGSize {
        let paneWidth = proposal.width ?? breakpoint
        let layout = Self.metrics(
            paneWidth: paneWidth,
            breakpoint: breakpoint,
            spacing: spacing,
            singleColumnMaxWidth: singleColumnMaxWidth,
            maxGridWidth: maxGridWidth,
            horizontalPadding: horizontalPadding
        )
        let columns = split(subviews, count: layout.columns)
        let heights = columns.map { stackHeight($0, width: layout.columnWidth) }
        return CGSize(width: paneWidth, height: heights.max() ?? 0)
    }

    func placeSubviews(in bounds: CGRect, proposal _: ProposedViewSize, subviews: Subviews, cache _: inout Void) {
        let layout = Self.metrics(
            paneWidth: bounds.width,
            breakpoint: breakpoint,
            spacing: spacing,
            singleColumnMaxWidth: singleColumnMaxWidth,
            maxGridWidth: maxGridWidth,
            horizontalPadding: horizontalPadding
        )
        let columns = split(subviews, count: layout.columns)
        for (index, column) in columns.enumerated() {
            let x = bounds.minX + horizontalPadding + CGFloat(index) * (layout.columnWidth + spacing)
            place(column, x: x, top: bounds.minY, width: layout.columnWidth)
        }
    }

    private func split(_ subviews: Subviews, count: Int) -> [[LayoutSubview]] {
        let all = Array(subviews)
        guard count == 2 else { return [all] }
        let splitIndex = min(leading, all.count)
        return [Array(all[..<splitIndex]), Array(all[splitIndex...])]
    }

    private func stackHeight(_ column: [LayoutSubview], width: CGFloat) -> CGFloat {
        let heights = column.map { $0.sizeThatFits(ProposedViewSize(width: width, height: nil)).height }
        let gaps = CGFloat(max(column.count - 1, 0)) * spacing
        return heights.reduce(0, +) + gaps
    }

    private func place(_ column: [LayoutSubview], x: CGFloat, top: CGFloat, width: CGFloat) {
        var y = top
        for subview in column {
            let proposal = ProposedViewSize(width: width, height: nil)
            let height = subview.sizeThatFits(proposal).height
            subview.place(at: CGPoint(x: x, y: y), proposal: proposal)
            y += height + spacing
        }
    }
}
