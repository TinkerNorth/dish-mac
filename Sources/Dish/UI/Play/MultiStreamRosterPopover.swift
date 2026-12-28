// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishTokens
import SwiftUI

/// Admin-only Protocol 8 viewer roster popover anchored to the Play Command Overlay (D-106).
struct MultiStreamRosterPopover: View {

    let visual: MultiStreamRosterVisual
    let onSetInputPolicy: (UInt32, StreamInputControlMode) -> Void
    let onRemoveViewer: (UInt32) -> Void
    let onTogglePanicMute: (Bool) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: DishSpace.s4) {
            HStack(spacing: DishSpace.s3) {
                Text(visual.title)
                    .dishFont(.heading)
                    .foregroundColor(DishTheme.onSurface)
                Spacer(minLength: DishSpace.s2)
                Button(visual.panicMuteTitle) {
                    onTogglePanicMute(!visual.panicMuteActive)
                }
                .buttonStyle(.bordered)
                .tint(visual.panicMuteTint)
                .buttonBorderShape(.roundedRectangle(radius: DishSize.controlRadius))
                .controlSize(.small)
            }

            if let note = visual.panicMuteNote {
                Text(note)
                    .dishFont(.caption)
                    .foregroundColor(DishTheme.warning)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if visual.rows.isEmpty {
                Text(visual.emptyText)
                    .dishFont(.detail)
                    .foregroundColor(DishTheme.muted)
            } else {
                VStack(alignment: .leading, spacing: DishSpace.s3) {
                    ForEach(visual.rows) { row in
                        rosterRow(row)
                    }
                }
            }
        }
        .padding(DishSpace.s5)
        .frame(minWidth: DishSize.overlayWidth)
    }

    private func rosterRow(_ row: MultiStreamRosterRowVisual) -> some View {
        HStack(alignment: .center, spacing: DishSpace.s3) {
            VStack(alignment: .leading, spacing: DishSpace.s1) {
                HStack(spacing: DishSpace.s2) {
                    Text(row.deviceName)
                        .dishFont(.body)
                        .foregroundColor(DishTheme.onSurface)
                        .lineLimit(1)
                    if let admin = row.adminBadge {
                        Text(admin)
                            .dishFont(.caption)
                            .foregroundColor(DishTheme.primary)
                    }
                }
                Text(row.detailLine)
                    .dishFont(.caption)
                    .foregroundColor(DishTheme.muted)
                    .lineLimit(1)
            }
            Spacer(minLength: DishSpace.s2)
            rosterRowControls(row)
        }
    }

    @ViewBuilder
    private func rosterRowControls(_ row: MultiStreamRosterRowVisual) -> some View {
        Button {
            onSetInputPolicy(row.id, row.nextPolicyMode)
        } label: {
            HStack(spacing: DishSpace.s1) {
                Image(systemName: row.policySymbolName)
                    .dishFont(.caption)
                Text(row.policyLabel)
                    .dishFont(.caption)
            }
        }
        .buttonStyle(.bordered)
        .tint(row.policyTint)
        .buttonBorderShape(.roundedRectangle(radius: DishSize.controlRadius))
        .controlSize(.small)
        .disabled(!row.canManage)

        if row.canManage {
            Button(role: .destructive) {
                onRemoveViewer(row.id)
            } label: {
                Image(systemName: "xmark")
                    .dishFont(.caption)
            }
            .buttonStyle(.bordered)
            .buttonBorderShape(.roundedRectangle(radius: DishSize.controlRadius))
            .controlSize(.small)
            .help(row.removeLabel)
            .accessibilityLabel(row.removeLabel)
        }
    }
}
