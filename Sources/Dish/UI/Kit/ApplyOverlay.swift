// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import SwiftUI

enum ApplyStepPhase: Equatable {
    case pending
    case active
    case done
    case failed
}

struct ApplyStepRow: Equatable, Identifiable {
    let id: Int
    let title: String
    let phase: ApplyStepPhase
}

/// The line under the steps once a run ends, in its tone.
struct ApplyResultLine: Equatable {
    let text: String
    let color: Color
}

struct ApplyOverlayState: Equatable {
    let eyebrow: String
    let heading: String
    let message: String
    let steps: [ApplyStepRow]
    let result: ApplyResultLine?
    /// Present only while the run may still be cancelled.
    let cancel: String?
    /// Present once the run has ended.
    let close: String?
}

/// "Applying binding…" over the page that started it, not a sheet: one row
/// per step with its state, the outcome once there is one, Cancel while it
/// is honoured and a way back once the run has ended. Bounded to
/// `sheet-max-width` (560 pt) and scrolls cleanly inside short 560 pt windows
/// with pinned actions (D-80 Law 4).
struct ApplyOverlay: View {
    let state: ApplyOverlayState
    let cancel: () -> Void
    let close: () -> Void

    var body: some View {
        ZStack {
            DishTheme.scrim
            ViewThatFits(in: .vertical) {
                card(scrollable: false)
                card(scrollable: true)
            }
            .padding(DishSpace.page)
        }
    }

    private func card(scrollable: Bool) -> some View {
        VStack(alignment: .leading, spacing: DishSpace.s5) {
            if scrollable {
                ScrollView {
                    details
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            } else {
                details
            }
            buttons
        }
        .padding(DishSpace.s8)
        .frame(minWidth: DishSize.overlayWidth, maxWidth: DishSize.sheetMaxWidth, alignment: .leading)
        .background(DishTheme.surface)
        .clipShape(RoundedRectangle(cornerRadius: DishSize.cardRadius))
    }

    private var details: some View {
        VStack(alignment: .leading, spacing: DishSpace.s5) {
            Text(state.eyebrow)
                .textCase(.uppercase)
                .dishFont(.mono)
                .foregroundColor(DishTheme.primary)
            Text(state.heading)
                .dishFont(.title)
                .foregroundColor(DishTheme.onSurface)
                .fixedSize(horizontal: false, vertical: true)
            Text(state.message)
                .dishFont(.detail)
                .foregroundColor(DishTheme.muted)
                .fixedSize(horizontal: false, vertical: true)
            ForEach(state.steps) { step in
                ApplyStepLine(step: step)
            }
            if let result = state.result {
                Text(result.text)
                    .dishFont(.detail)
                    .foregroundColor(result.color)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var buttons: some View {
        HStack {
            Spacer()
            if let cancelTitle = state.cancel {
                Button(cancelTitle, action: cancel)
                    .buttonStyle(.bordered)
                    .buttonBorderShape(.roundedRectangle(radius: DishSize.controlRadius))
            }
            if let closeTitle = state.close {
                Button(action: close) {
                    Text(closeTitle)
                        .foregroundColor(DishTheme.onPrimary)
                }
                .buttonStyle(.borderedProminent)
                .tint(DishTheme.primary)
                .buttonBorderShape(.roundedRectangle(radius: DishSize.controlRadius))
                .keyboardShortcut(.defaultAction)
            }
        }
    }
}

private struct ApplyStepLine: View {
    let step: ApplyStepRow

    var body: some View {
        HStack(spacing: DishSpace.s4) {
            marker
                .frame(width: DishSize.buttonSpinner, height: DishSize.buttonSpinner)
            Text(step.title)
                .dishFont(.detail)
                .foregroundColor(step.phase == .pending ? DishTheme.muted : DishTheme.onSurface)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder
    private var marker: some View {
        switch step.phase {
        case .pending:
            Circle().stroke(DishTheme.outline, lineWidth: DishSize.hairline)
        case .active:
            DishSpinner(size: DishSize.buttonSpinner)
        case .done:
            Image(systemName: "checkmark").dishFont(.caption).foregroundColor(DishTheme.success)
        case .failed:
            Image(systemName: "xmark").dishFont(.caption).foregroundColor(DishTheme.error)
        }
    }
}
