// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import SwiftUI

/// Discovery has one spoken status, including when Reduce Motion parks the bar.
struct DiscoveryProgress: View {
    let label: String

    var body: some View {
        HStack(spacing: DishSpace.s4) {
            DishBar().accessibilityHidden(true)
            Text(label)
                .dishFont(.detail)
                .foregroundColor(DishTheme.muted)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// Setup's section eyebrow and scan commands.
struct ScanHeader: View {

    /// A button the header draws before Scan.
    struct Extra {
        let title: String
        let action: () -> Void
    }

    let title: String
    let scanTitle: String
    let scanEnabled: Bool
    let scan: () -> Void
    var extra: Extra?

    var body: some View {
        HStack(spacing: DishSpace.s4) {
            SectionHeader(title: title)
            Spacer()
            if let extra {
                Button(extra.title, action: extra.action)
                    .buttonStyle(.bordered)
                    .buttonBorderShape(.roundedRectangle(radius: DishSize.controlRadius))
            }
            Button(scanTitle, action: scan)
                .buttonStyle(.bordered)
                .buttonBorderShape(.roundedRectangle(radius: DishSize.controlRadius))
                .disabled(!scanEnabled)
        }
    }
}
