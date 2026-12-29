// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishTokens
import SwiftUI

/// Unified Play destination picker (`This Mac` / `Dish on TV` / `Chromecast and Cast TVs`)
/// shared by Home Play cards, PC Detail, and the Play Command Overlay (D-109).
/// Kept outside `UI/Kit/` per `ImportBoundariesTests`.
struct PlayDestinationPopover: View {

    let visual: PlayDestinationVisual
    let onSelect: (String?) -> Void
    let onRefresh: () -> Void

    @State private var showAdvancedWebCast = false

    var body: some View {
        VStack(alignment: .leading, spacing: DishSpace.s4) {
            HStack(spacing: DishSpace.s3) {
                Text(visual.title)
                    .dishFont(.heading)
                    .foregroundColor(DishTheme.onSurface)
                Spacer(minLength: DishSpace.s2)
                Button(visual.refreshLabel, action: onRefresh)
                    .buttonStyle(.bordered)
                    .buttonBorderShape(.roundedRectangle(radius: DishSize.controlRadius))
                    .controlSize(.small)
            }

            destinationRow(visual.thisMacOption)

            if !visual.dishOnTvOptions.isEmpty {
                groupSection(title: visual.dishOnTvGroupTitle, options: visual.dishOnTvOptions)
            }

            if !visual.chromecastOptions.isEmpty {
                groupSection(title: visual.chromecastGroupTitle, options: visual.chromecastOptions)
            }

            if let toggleLabel = visual.advancedWebCastToggleLabel {
                Button(toggleLabel) {
                    showAdvancedWebCast.toggle()
                }
                .buttonStyle(DishWashButtonStyle(cornerRadius: DishSize.controlRadius))
                .dishFont(.caption)
                .foregroundColor(DishTheme.muted)
            }

            if showAdvancedWebCast {
                VStack(alignment: .leading, spacing: DishSpace.s2) {
                    ForEach(visual.hiddenWebCastOptions) { option in
                        destinationRow(option)
                    }
                }
            }

            if let blocked = visual.castBlockedNote {
                Text(blocked)
                    .dishFont(.caption)
                    .foregroundColor(DishTheme.warning)
                    .fixedSize(horizontal: false, vertical: true)
            } else if let searching = visual.searchingText {
                HStack(spacing: DishSpace.s2) {
                    DishSpinner(size: DishSize.buttonSpinner)
                    Text(searching)
                        .dishFont(.caption)
                        .foregroundColor(DishTheme.muted)
                }
            } else if let empty = visual.emptyTvsText {
                Text(empty)
                    .dishFont(.caption)
                    .foregroundColor(DishTheme.muted)
            }
        }
        .padding(DishSpace.s5)
        .frame(minWidth: DishSize.overlayWidth)
    }

    private func groupSection(title: String, options: [PlayDestinationOption]) -> some View {
        VStack(alignment: .leading, spacing: DishSpace.s2) {
            Text(title)
                .dishFont(.caption)
                .foregroundColor(DishTheme.muted)
            ForEach(options) { option in
                destinationRow(option)
            }
        }
    }

    private func destinationRow(_ option: PlayDestinationOption) -> some View {
        Button {
            onSelect(option.targetId)
        } label: {
            HStack(spacing: DishSpace.s3) {
                Image(systemName: option.symbolName)
                    .dishFont(.body)
                VStack(alignment: .leading, spacing: DishSpace.s1) {
                    HStack(spacing: DishSpace.s2) {
                        Text(option.title)
                            .dishFont(.body)
                            .lineLimit(1)
                        if let badge = option.badgeText {
                            Text(badge)
                                .dishFont(.caption)
                                .foregroundColor(DishTheme.primary)
                        }
                    }
                    if !option.subtitle.isEmpty {
                        Text(option.subtitle)
                            .dishFont(.caption)
                            .foregroundColor(DishTheme.muted)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 0)
                if option.isSelected {
                    Image(systemName: "checkmark")
                        .dishFont(.detail)
                        .foregroundColor(DishTheme.primary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, DishSpace.s1)
        }
        .buttonStyle(.bordered)
        .tint(option.tint)
        .buttonBorderShape(.roundedRectangle(radius: DishSize.controlRadius))
        .disabled(option.isDisabled)
    }
}
