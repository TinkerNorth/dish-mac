// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishEngine
import SwiftUI

/// "Help support this controller": a guided press sequence over one device,
/// opened alongside macOS while the page shows, then the report as
/// read-only text with Copy and "Open a GitHub issue". Nothing leaves the
/// Mac unless the user pastes it.
struct HelpSupportPage: View {

    @Environment(DiagnosticsStore.self) var diagnosticsStore
    @Environment(SettingsStore.self) var settingsStore
    @Environment(\.pasteboard) private var pasteboard
    @Environment(\.openURL) private var openURL
    @State private var copied = false
    let deviceKey: String

    private var state: HelpSupportPageState {
        helpSupportPageState(deviceKey: deviceKey, capture: diagnosticsStore.supportCaptureFacts)
    }

    var body: some View {
        let state = state
        ScrollView {
            VStack(alignment: .leading, spacing: DishSpace.s6) {
                Text(state.intro)
                    .dishFont(.detail)
                    .foregroundColor(DishTheme.muted)
                    .fixedSize(horizontal: false, vertical: true)
                content(state.content)
            }
            .dishReadingColumn()
        }
        .onAppear { settingsStore.pageAppeared(.helpSupport(deviceKey: deviceKey)) }
        .onDisappear { settingsStore.pageDisappeared(.helpSupport(deviceKey: deviceKey)) }
    }

    @ViewBuilder
    private func content(_ content: HelpSupportContent) -> some View {
        switch content {
        case let .waiting(note):
            HStack(spacing: DishSpace.s4) {
                DishSpinner(size: DishSize.buttonSpinner)
                Text(note)
                    .dishFont(.detail)
                    .foregroundColor(DishTheme.onSurface)
            }
        case let .step(step):
            stepCard(step)
        case let .finished(result):
            resultCard(result)
        }
    }

    private func stepCard(_ step: SupportStepState) -> some View {
        InspectorCard {
            Text(step.device)
                .dishFont(.body)
                .foregroundColor(DishTheme.onSurface)
            Text(step.progress)
                .dishFont(.mono, tabular: true)
                .foregroundColor(DishTheme.muted)
            Text(step.prompt)
                .dishFont(.title)
                .foregroundColor(DishTheme.primary)
                .fixedSize(horizontal: false, vertical: true)
            Text(step.seen)
                .dishFont(.mono)
                .foregroundColor(DishTheme.muted)
            HStack(spacing: DishSpace.s4) {
                Button(action: diagnosticsStore.nextSupportStep) {
                    Text(step.next)
                        .foregroundColor(DishTheme.onPrimary)
                }
                .buttonStyle(.borderedProminent)
                .tint(DishTheme.primary)
                .buttonBorderShape(.roundedRectangle(radius: DishSize.controlRadius))
                Button(step.skip, action: diagnosticsStore.skipSupportStep)
                    .buttonStyle(.bordered)
                    .buttonBorderShape(.roundedRectangle(radius: DishSize.controlRadius))
            }
        }
    }

    private func resultCard(_ result: SupportResultState) -> some View {
        VStack(alignment: .leading, spacing: DishSpace.s4) {
            FlowLayout(spacing: DishSpace.s4) {
                Button(result.copy) { copy(result.text) }
                    .buttonStyle(.bordered)
                    .buttonBorderShape(.roundedRectangle(radius: DishSize.controlRadius))
                if let url = result.issueURL {
                    Button(result.issue) { openURL(url) }
                        .buttonStyle(.bordered)
                        .buttonBorderShape(.roundedRectangle(radius: DishSize.controlRadius))
                }
                if copied {
                    Text(result.copied)
                        .dishFont(.caption)
                        .foregroundColor(DishTheme.success)
                }
            }
            Text(result.note)
                .dishFont(.caption)
                .foregroundColor(DishTheme.muted)
            InspectorCard {
                Text(result.text)
                    .dishFont(.mono)
                    .foregroundColor(DishTheme.onSurface)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func copy(_ text: String) {
        pasteboard.copy(text)
        copied = true
    }
}
