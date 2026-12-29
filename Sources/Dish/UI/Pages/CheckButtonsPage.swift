// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishEngine
import SwiftUI

/// "Check the buttons" for one generic pad, pushed from its card's "Layout
/// guessed" chip or its menu: the walk asks for one control at a time and
/// the pad's next raw change becomes it, with Skip, Reset to defaults and
/// the whole table under the prompt. The engine listens while the page shows.
struct CheckButtonsPage: View {

    @Environment(DiagnosticsStore.self) var diagnosticsStore
    @Environment(SettingsStore.self) var settingsStore
    let slotId: String

    private var state: CheckButtonsPageState {
        checkButtonsPageState(slotId: slotId, buttonCheck: diagnosticsStore.buttonCheckFacts)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: DishSpace.s6) {
                content(state.content)
            }
            .dishReadingColumn()
        }
        .sensoryFeedback(.success, trigger: state.captureStep) { previous, current in
            isButtonCaptureAdvance(from: previous, to: current)
        }
        .onAppear { settingsStore.pageAppeared(.checkButtons(slotId: slotId)) }
        .onDisappear { settingsStore.pageDisappeared(.checkButtons(slotId: slotId)) }
    }

    @ViewBuilder
    private func content(_ content: CheckButtonsContent) -> some View {
        switch content {
        case .waiting:
            DishSpinner(size: DishSize.buttonSpinner)
        case let .missing(title, body), let .notRemappable(title, body):
            EmptyStateCard(title: title, message: body)
        case let .walking(walk):
            walkCard(walk)
            rows(walk.rows)
            Text(walk.footnote)
                .dishFont(.caption)
                .foregroundColor(DishTheme.muted)
        }
    }

    private func walkCard(_ walk: CheckButtonsWalkState) -> some View {
        InspectorCard {
            Text(walk.name)
                .dishFont(.body)
                .foregroundColor(DishTheme.onSurface)
            if let progress = walk.progress {
                Text(progress)
                    .dishFont(.mono, tabular: true)
                    .foregroundColor(DishTheme.muted)
            }
            Text(walk.prompt)
                .dishFont(.title)
                .foregroundColor(DishTheme.primary)
                .fixedSize(horizontal: false, vertical: true)
            FlowLayout(spacing: DishSpace.s4) {
                if let skip = walk.skip {
                    Button(skip, action: diagnosticsStore.skipButtonCheckStep)
                        .buttonStyle(.bordered)
                        .buttonBorderShape(.roundedRectangle(radius: DishSize.controlRadius))
                }
                if let again = walk.checkAgain {
                    Button(again, action: diagnosticsStore.restartButtonCheck)
                        .buttonStyle(.bordered)
                        .buttonBorderShape(.roundedRectangle(radius: DishSize.controlRadius))
                }
                Button(walk.reset, action: diagnosticsStore.resetButtonCheck)
                    .buttonStyle(.bordered)
                    .buttonBorderShape(.roundedRectangle(radius: DishSize.controlRadius))
            }
        }
    }

    private func rows(_ rows: [RemapRowState]) -> some View {
        InspectorCard {
            ForEach(rows) { row in
                HStack(spacing: DishSpace.s4) {
                    Text(row.label)
                        .dishFont(.detail)
                        .foregroundColor(row.ink)
                    Spacer(minLength: DishSpace.s4)
                    Text(row.value)
                        .dishFont(.mono)
                        .foregroundColor(row.ink)
                }
            }
        }
    }
}
