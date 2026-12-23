// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import SwiftUI

/// Each candidate removes a whole glyph. VoiceOver always gets the complete list.
struct BindingGlyphStrip: View {
    let row: BindingFeatureRow

    var body: some View {
        Group {
            if row.items.isEmpty {
                Text(verbatim: "–")
            } else {
                ViewThatFits(in: .horizontal) {
                    ForEach((1 ... row.items.count).reversed(), id: \.self) { count in
                        HStack(spacing: DishSpace.s4) {
                            ForEach(row.items.prefix(count)) { item in
                                Image(systemName: item.symbol)
                            }
                            if count < row.items.count {
                                Image(systemName: "ellipsis")
                            }
                        }
                        .fixedSize()
                    }
                    Image(systemName: "ellipsis")
                }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(row.spoken))
    }
}

/// The editor keeps the complete live lists beside the saved route even while drafting.
struct BindingFeaturesDetail: View {
    let features: BindingFeatures?

    var body: some View {
        if let features {
            VStack(alignment: .leading, spacing: DishSpace.s3) {
                Text(features.sent.spoken)
                Text(features.received.spoken)
            }
            .dishFont(.caption)
            .foregroundStyle(DishTheme.muted)
        }
    }
}
