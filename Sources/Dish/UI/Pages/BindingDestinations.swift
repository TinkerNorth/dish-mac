// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import SwiftUI

/// Where the pad goes: the paired satellites, then the Moonlight hosts in
/// their own list, because the two pair differently; or, with nowhere to
/// go, the way to Connections.
struct DestinationSection: View {
    let state: DestinationSectionState
    let pick: (String) -> Void
    let manage: () -> Void
    var custom: (() -> Void)?
    var pickApp: ((String, String) -> Void)?

    var body: some View {
        BindingSection(
            title: state.title,
            headerButton: BindingSection.HeaderButton(title: state.manage, action: manage)
        ) {
            if let empty = state.empty {
                EmptyStateCard(title: empty.title, message: empty.message) {
                    manageButton
                    if let custom {
                        Button(state.customConnection, action: custom)
                            .buttonStyle(.bordered)
                            .buttonBorderShape(.roundedRectangle(radius: DishSize.controlRadius))
                    }
                }
            }
            ForEach(state.satellites) { row in
                destinationItem(row)
            }
            if !state.moonlight.isEmpty {
                Text(state.moonlightTitle)
                    .dishFont(.caption)
                    .foregroundColor(DishTheme.muted)
                ForEach(state.moonlight) { row in
                    destinationItem(row)
                }
            }
        }
    }

    @ViewBuilder
    private func destinationItem(_ row: DestinationRowState) -> some View {
        DestinationRow(state: row, pick: pick)
        if let status = row.moonlightStatus {
            Text(status)
                .dishFont(.caption)
                .foregroundColor(DishTheme.muted)
                .padding(.leading, DishSpace.s6)
        }
        if let app = row.moonlightApp, let pickApp {
            MoonlightAppPicker(state: app) { appId in
                pickApp(row.id, appId)
            }
            .padding(.leading, DishSpace.s6)
        }
    }

    private var manageButton: some View {
        Button(state.manage, action: manage)
            .buttonStyle(.bordered)
            .buttonBorderShape(.roundedRectangle(radius: DishSize.controlRadius))
    }
}

struct DestinationRow: View {
    let state: DestinationRowState
    let pick: (String) -> Void

    var body: some View {
        Button(action: pickThis) {
            HStack(spacing: DishSpace.s4) {
                StatusDot(color: state.dot)
                VStack(alignment: .leading, spacing: DishSpace.s1) {
                    HStack(spacing: DishSpace.s3) {
                        Text(state.title)
                            .dishFont(.body)
                            .foregroundColor(DishTheme.onSurface)
                        Text(state.kindLabel)
                            .dishFont(.caption)
                            .foregroundColor(DishTheme.muted)
                            .padding(.horizontal, DishSpace.s3)
                            .padding(.vertical, DishSpace.s1)
                            .background(DishTheme.surfaceDim)
                            .clipShape(RoundedRectangle(cornerRadius: DishSize.chipRadius, style: .continuous))
                    }
                    HStack(spacing: DishSpace.s3) {
                        Text(state.subtitle)
                            .dishFont(.caption)
                            .foregroundColor(DishTheme.muted)
                        if let latency = state.latencyText {
                            Text(latency)
                                .dishFont(.monoDetail, tabular: true)
                                .foregroundColor(DishTheme.muted)
                        }
                        if let slots = state.slotsText {
                            Text(slots)
                                .dishFont(.monoDetail, tabular: true)
                                .foregroundColor(DishTheme.muted)
                        }
                    }
                }
                Spacer(minLength: DishSpace.s4)
                StateChip(text: state.chip.text, color: state.chip.color)
                Image(systemName: state.checkmarkGlyph)
                    .dishFont(.heading)
                    .foregroundColor(state.checkmarkColor)
                    .frame(width: DishSize.glyphMd, alignment: .center)
            }
            .padding(DishSpace.s4)
            .background(state.fillColor)
            .overlay(
                RoundedRectangle(cornerRadius: DishSize.tileRadius, style: .continuous)
                    .strokeBorder(
                        state.borderColor,
                        lineWidth: state.selected ? DishSize.selectedStroke : DishSize.hairline
                    )
            )
            .clipShape(RoundedRectangle(cornerRadius: DishSize.tileRadius, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(DishWashButtonStyle())
    }

    private func pickThis() {
        pick(state.id)
    }
}
