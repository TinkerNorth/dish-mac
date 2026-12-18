// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishTokens
import SwiftUI

/// The header over every page: the back chevron while a page is pushed, the
/// title, the live session pill (D-69 S0–S9) opening a multi-PC popover,
/// the app-wide microphone chip, and the status line. Values in, taps out.
struct ShellHeader: View {

    struct Actions {
        let back: () -> Void
        let configure: () -> Void
        let toggleMic: () -> Void
        let openPc: (String) -> Void
        let reconnectPc: (String) -> Void
        let disconnectPc: (String) -> Void
        let reconnectAllTrouble: () -> Void
    }

    let state: ShellState
    let backLabel: String
    let actions: Actions

    var body: some View {
        VStack(alignment: .leading, spacing: DishSpace.s4) {
            HStack(spacing: DishSpace.s6) {
                if state.showsBack {
                    Button(action: actions.back) {
                        Image(systemName: "chevron.left")
                            .dishFont(.body)
                            .foregroundColor(DishTheme.muted)
                            .frame(minWidth: DishSize.target, minHeight: DishSize.target)
                    }
                    .buttonStyle(DishWashButtonStyle())
                    .help(backLabel)
                    .accessibilityLabel(backLabel)
                }
                Text(state.title)
                    .dishFont(.title)
                    .foregroundColor(DishTheme.onSurface)
                    .lineLimit(1)
                if let pill = state.pill {
                    StreamingPill(state: pill, actions: actions)
                }
                if let mic = state.mic {
                    MicChip(state: mic, toggle: actions.toggleMic)
                }
                Spacer(minLength: 0)
            }
            subline
        }
        .padding(.horizontal, DishSpace.page)
        .padding(.top, DishSpace.s8)
        .padding(.bottom, DishSpace.s4)
    }

    @ViewBuilder
    private var subline: some View {
        switch state.subline {
        case let .status(headline, summary, accent):
            HStack(spacing: DishSpace.s4) {
                StatusDot(color: accent)
                Text(headline)
                    .dishFont(.body)
                    .foregroundColor(accent)
                Text(summary)
                    .dishFont(.detail)
                    .foregroundColor(DishTheme.muted)
            }
            .lineLimit(1)
        case let .note(text):
            Text(text)
                .dishFont(.detail)
                .foregroundColor(DishTheme.muted)
                .lineLimit(1)
        }
    }
}

/// The shell's live session pill (D-69 S0–S9) and non-modal multi-PC popover.
struct StreamingPill: View {
    let state: StreamingPillState
    let actions: ShellHeader.Actions

    @State private var popoverPresented = false

    var body: some View {
        Button {
            popoverPresented.toggle()
        } label: {
            HStack(spacing: DishSpace.s3) {
                StatusDot(color: state.dotColor)
                Text(state.text)
                    .dishFont(.monoDetail, tabular: true)
                    .foregroundColor(DishTheme.pillText)
                    .lineLimit(1)
            }
            .padding(.vertical, DishSpace.s2)
            .padding(.horizontal, DishSpace.s5)
            .frame(minHeight: DishSize.target)
            .background(Capsule(style: .continuous).fill(state.hasTrouble ? DishTheme.warningFill : DishTheme.pillFill))
            .overlay(Capsule(style: .continuous).stroke(DishTheme.outline, lineWidth: DishSize.hairline))
        }
        .buttonStyle(DishWashButtonStyle(cornerRadius: DishRadius.pill))
        .help(state.help)
        .accessibilityLabel(state.text)
        .popover(isPresented: $popoverPresented, arrowEdge: .bottom) {
            LiveSessionPopover(state: state, actions: actions) {
                popoverPresented = false
            }
        }
    }
}

private struct LiveSessionPopover: View {
    let state: StreamingPillState
    let actions: ShellHeader.Actions
    let dismiss: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: DishSpace.s5) {
            HStack(spacing: DishSpace.s4) {
                Text(state.keepAwakeNote)
                    .dishFont(.caption)
                    .foregroundColor(DishTheme.muted)
                Spacer(minLength: DishSpace.s4)
                Button(state.configure) {
                    dismiss()
                    actions.configure()
                }
                .buttonStyle(.bordered)
                .accessibilityLabel(state.configureHelp)
            }
            if let groupLabel = state.reconnectGroupLabel {
                Button(groupLabel) {
                    actions.reconnectAllTrouble()
                }
                .buttonStyle(.borderedProminent)
                .tint(DishTheme.primary)
            }
            Divider()
                .background(DishTheme.outline)
            ScrollView {
                VStack(alignment: .leading, spacing: DishSpace.s4) {
                    ForEach(state.rows) { row in
                        LiveSessionRowView(row: row, actions: actions, dismiss: dismiss)
                    }
                }
            }
            .frame(maxHeight: DishSize.reportPreviewHeight)
        }
        .padding(DishSpace.s6)
        .frame(minWidth: DishSize.overlayWidth, maxWidth: DishSize.sheetMaxWidth)
        .background(DishTheme.surface)
    }
}

private struct LiveSessionRowView: View {
    let row: LiveSessionRowState
    let actions: ShellHeader.Actions
    let dismiss: () -> Void

    var body: some View {
        HStack(spacing: DishSpace.s4) {
            StatusDot(color: row.tone)
            VStack(alignment: .leading, spacing: DishSpace.s1) {
                Text(row.name)
                    .dishFont(.heading)
                    .foregroundColor(DishTheme.onSurface)
                    .lineLimit(1)
                Text(row.detail)
                    .dishFont(.monoDetail, tabular: true)
                    .foregroundColor(row.tone)
                    .lineLimit(1)
            }
            Spacer(minLength: DishSpace.s2)
            if let reconnectLabel = row.reconnectLabel {
                Button(reconnectLabel) { actions.reconnectPc(row.id) }
                    .buttonStyle(.bordered)
            }
            if let disconnectLabel = row.disconnectLabel {
                Button(disconnectLabel) { actions.disconnectPc(row.id) }
                    .buttonStyle(.bordered)
            }
            Button(row.openLabel) {
                dismiss()
                actions.openPc(row.id)
            }
            .buttonStyle(.bordered)
        }
    }
}

/// Live wears the error tone: an open microphone is what the app reserves
/// that colour for. Muted stays visible but calm, so the mute can be undone.
struct MicChip: View {
    let state: MicChipState
    let toggle: () -> Void

    var body: some View {
        Button(action: toggle) {
            Text(state.text)
                .textCase(.uppercase)
                .dishFont(.monoDetail)
                .tracking(DishTokens.DishFont.eyebrowTracking)
                .foregroundColor(state.live ? DishTheme.micChipLive : DishTheme.muted)
                .padding(.vertical, DishSpace.s2)
                .padding(.horizontal, DishSpace.s5)
                .frame(minHeight: DishSize.target)
                .background(RoundedRectangle(cornerRadius: DishSize.chipRadius)
                    .fill(state.live ? DishTheme.errorFill : DishTheme.surfaceDim))
                .overlay(RoundedRectangle(cornerRadius: DishSize.chipRadius).stroke(DishTheme.outline, lineWidth: DishSize.hairline))
        }
        .buttonStyle(DishWashButtonStyle())
        .help(state.help)
        .accessibilityLabel(state.help)
    }
}
