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

    struct Cache {
        var lastWidth: CGFloat = -1
        var metrics = Metrics(columns: 1, columnWidth: 0)
        var subviewHeights: [CGFloat] = []
        var totalHeight: CGFloat = 0
    }

    func makeCache(subviews: Subviews) -> Cache {
        var cache = Cache()
        cache.subviewHeights.reserveCapacity(subviews.count)
        return cache
    }

    func updateCache(_ cache: inout Cache, subviews: Subviews) {
        cache.lastWidth = -1
        cache.subviewHeights.removeAll(keepingCapacity: true)
        cache.subviewHeights.reserveCapacity(subviews.count)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) -> CGSize {
        let paneWidth = proposal.width ?? breakpoint
        ensureMeasured(paneWidth: paneWidth, subviews: subviews, cache: &cache)
        return CGSize(width: paneWidth, height: cache.totalHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal _: ProposedViewSize, subviews: Subviews, cache: inout Cache) {
        ensureMeasured(paneWidth: bounds.width, subviews: subviews, cache: &cache)
        let layout = cache.metrics
        let ranges = columnRanges(count: subviews.count, columns: layout.columns)
        for (columnIndex, range) in ranges.enumerated() {
            let x = bounds.minX + horizontalPadding + CGFloat(columnIndex) * (layout.columnWidth + spacing)
            place(range, subviews: subviews, heights: cache.subviewHeights, x: x, top: bounds.minY, width: layout.columnWidth)
        }
    }

    private func ensureMeasured(paneWidth: CGFloat, subviews: Subviews, cache: inout Cache) {
        if cache.lastWidth == paneWidth, cache.subviewHeights.count == subviews.count {
            return
        }
        let layout = Self.metrics(
            paneWidth: paneWidth,
            breakpoint: breakpoint,
            spacing: spacing,
            singleColumnMaxWidth: singleColumnMaxWidth,
            maxGridWidth: maxGridWidth,
            horizontalPadding: horizontalPadding
        )
        let proposal = ProposedViewSize(width: layout.columnWidth, height: nil)
        cache.subviewHeights.removeAll(keepingCapacity: true)
        for subview in subviews {
            cache.subviewHeights.append(subview.sizeThatFits(proposal).height)
        }
        let ranges = columnRanges(count: subviews.count, columns: layout.columns)
        var maxHeight: CGFloat = 0
        for range in ranges {
            let sum = range.reduce(CGFloat(0)) { $0 + cache.subviewHeights[$1] }
            let gaps = CGFloat(max(range.count - 1, 0)) * spacing
            maxHeight = max(maxHeight, sum + gaps)
        }
        cache.metrics = layout
        cache.totalHeight = maxHeight
        cache.lastWidth = paneWidth
    }

    private func columnRanges(count: Int, columns: Int) -> [Range<Int>] {
        guard columns == 2 else { return [0 ..< count] }
        let splitIndex = min(leading, count)
        return [0 ..< splitIndex, splitIndex ..< count]
    }

    private func place(
        _ range: Range<Int>,
        subviews: Subviews,
        heights: [CGFloat],
        x: CGFloat,
        top: CGFloat,
        width: CGFloat
    ) {
        let proposal = ProposedViewSize(width: width, height: nil)
        var y = top
        for index in range {
            subviews[index].place(at: CGPoint(x: x, y: y), proposal: proposal)
            y += heights[index] + spacing
        }
    }
}
