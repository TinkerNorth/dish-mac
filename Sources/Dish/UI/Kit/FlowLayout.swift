// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import SwiftUI

/// Chips in reading order, wrapping onto the next line rather than losing
/// one labelled fact off the edge.
struct FlowLayout: Layout {
    let spacing: CGFloat

    struct Cache {
        struct Row {
            var members: [Int] = []
            var width: CGFloat = 0
            var height: CGFloat = 0
        }

        var sizes: [CGSize] = []
        var lastWidth: CGFloat = -1
        var rows: [Row] = []
        var totalHeight: CGFloat = 0
        var widestRow: CGFloat = 0
    }

    func makeCache(subviews: Subviews) -> Cache {
        var cache = Cache()
        cache.sizes = subviews.map { $0.sizeThatFits(.unspecified) }
        return cache
    }

    func updateCache(_ cache: inout Cache, subviews: Subviews) {
        cache.sizes = subviews.map { $0.sizeThatFits(.unspecified) }
        cache.lastWidth = -1
        cache.rows.removeAll(keepingCapacity: true)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) -> CGSize {
        let width = proposal.width ?? .infinity
        ensureLayout(width: width, subviews: subviews, cache: &cache)
        return CGSize(width: proposal.width ?? cache.widestRow, height: cache.totalHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal _: ProposedViewSize, subviews: Subviews, cache: inout Cache) {
        ensureLayout(width: bounds.width, subviews: subviews, cache: &cache)
        var y = bounds.minY
        for row in cache.rows {
            var x = bounds.minX
            for index in row.members {
                let size = cache.sizes[index]
                subviews[index].place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
                x += size.width + spacing
            }
            y += row.height + spacing
        }
    }

    private func ensureLayout(width: CGFloat, subviews: Subviews, cache: inout Cache) {
        if cache.sizes.count != subviews.count {
            cache.sizes = subviews.map { $0.sizeThatFits(.unspecified) }
            cache.lastWidth = -1
        }
        guard cache.lastWidth != width else { return }
        var rows: [Cache.Row] = []
        var current = Cache.Row()
        for index in cache.sizes.indices {
            let size = cache.sizes[index]
            let step = current.members.isEmpty ? size.width : current.width + spacing + size.width
            if step > width, !current.members.isEmpty {
                rows.append(current)
                current = Cache.Row()
            }
            current.width = current.members.isEmpty ? size.width : current.width + spacing + size.width
            current.height = max(current.height, size.height)
            current.members.append(index)
        }
        if !current.members.isEmpty {
            rows.append(current)
        }
        cache.rows = rows
        cache.totalHeight = rows.reduce(CGFloat(0)) { $0 + $1.height }
            + spacing * CGFloat(max(rows.count - 1, 0))
        cache.widestRow = rows.map(\.width).max() ?? 0
        cache.lastWidth = width
    }
}
