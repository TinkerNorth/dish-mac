// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishEngine
import SwiftUI

/// The crash report the user reviews before anything leaves this Mac: the
/// redacted text, a copy, a prefilled issue in the browser, or the bin.
struct CrashReportPage: View {

    @Environment(DiagnosticsStore.self) var diagnosticsStore
    @Environment(SettingsStore.self) var settingsStore
    @Environment(NavigationStore.self) var navigation
    @Environment(\.pasteboard) private var pasteboard
    @Environment(\.openURL) private var openURL
    @State private var copied = false

    private let words = L10n.app

    private var state: CrashReportPageState {
        crashReportPageState(facts: diagnosticsStore.crashReportFacts)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: DishSpace.s6) {
            Text(words.crashReportIntro)
                .dishFont(.detail)
                .foregroundColor(DishTheme.muted)
                .fixedSize(horizontal: false, vertical: true)
            reportText
            actions
        }
        .frame(maxWidth: DishSize.contentMaxReading, alignment: .leading)
        .padding(DishSpace.page)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .onAppear { settingsStore.pageAppeared(.crashReport) }
    }

    private var reportText: some View {
        ScrollView {
            Text(state.report)
                .dishFont(.mono)
                .foregroundColor(DishTheme.onSurface)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(DishSpace.s5)
        }
        .frame(maxHeight: .infinity)
        .background(DishTheme.surfaceDim)
        .clipShape(RoundedRectangle(cornerRadius: DishSize.cardRadius))
    }

    private var actions: some View {
        HStack(spacing: DishSpace.s4) {
            Button(words.copy, action: copyReport)
                .buttonStyle(.bordered)
                .buttonBorderShape(.roundedRectangle(radius: DishSize.controlRadius))
            if copied {
                Text(words.reportCopied)
                    .dishFont(.caption)
                    .foregroundColor(DishTheme.success)
            }
            Spacer()
            Button(words.discard, action: discard)
                .buttonStyle(.bordered)
                .buttonBorderShape(.roundedRectangle(radius: DishSize.controlRadius))
            Button(action: openIssue) {
                Text(words.reportOnGitHub)
                    .foregroundColor(DishTheme.onPrimary)
            }
            .buttonStyle(.borderedProminent)
            .tint(DishTheme.primary)
            .buttonBorderShape(.roundedRectangle(radius: DishSize.controlRadius))
            .keyboardShortcut(.defaultAction)
        }
    }

    private func copyReport() {
        pasteboard.copy(state.report)
        copied = true
    }

    private func discard() {
        diagnosticsStore.discardCrashLog()
        navigation.send(.pop)
    }

    private func openIssue() {
        guard let url = state.issueURL else { return }
        openURL(url)
    }
}
