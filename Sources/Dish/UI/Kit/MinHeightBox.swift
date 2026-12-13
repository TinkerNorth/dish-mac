// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import SwiftUI

/// Places a single child at `max(intrinsicHeight, minHeight)` while proposing
/// the full resolved height to the child so internal spacers align footers
/// cleanly without ever clipping taller Default or Large content (D-25, D-80).
struct MinHeightBox: Layout {

    let minHeight: CGFloat

    static func resolvedHeight(intrinsicHeight: CGFloat, minHeight: CGFloat) -> CGFloat {
        max(intrinsicHeight, minHeight)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache _: inout Void) -> CGSize {
        guard let child = subviews.first else {
            return CGSize(width: proposal.width ?? 0, height: minHeight)
        }
        let natural = child.sizeThatFits(ProposedViewSize(width: proposal.width, height: nil))
        let width = proposal.width ?? natural.width
        return CGSize(width: width, height: Self.resolvedHeight(intrinsicHeight: natural.height, minHeight: minHeight))
    }

    func placeSubviews(in bounds: CGRect, proposal _: ProposedViewSize, subviews: Subviews, cache _: inout Void) {
        guard let child = subviews.first else { return }
        let childProposal = ProposedViewSize(width: bounds.width, height: bounds.height)
        child.place(at: bounds.origin, proposal: childProposal)
    }
}
