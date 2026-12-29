// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishEngine
import SwiftUI

/// Report a problem, Ask a question and Save diagnostics: the first two
/// open the report page, which hands the file to the person's own mail app;
/// the third saves the file where they pick.
struct DiagnosticsMailSection: View {

    @Environment(DiagnosticsStore.self) var diagnosticsStore
    @Environment(NavigationStore.self) var navigation
    @Environment(\.diagnosticsMailer) private var mailer
    @State private var failed = false

    private let words = L10n.app

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            FlowLayout(spacing: DishSpace.s4) {
                Button(words.reportAProblem, action: reportAProblem)
                    .buttonStyle(.bordered)
                    .buttonBorderShape(.roundedRectangle(radius: DishSize.controlRadius))
                Button(words.askAQuestion, action: askAQuestion)
                    .buttonStyle(.bordered)
                    .buttonBorderShape(.roundedRectangle(radius: DishSize.controlRadius))
                Button(words.saveDiagnostics, action: save)
                    .buttonStyle(.bordered)
                    .buttonBorderShape(.roundedRectangle(radius: DishSize.controlRadius))
            }
            Text(words.emailDiagnosticsDetail)
                .dishFont(.caption)
                .foregroundColor(DishTheme.muted)
                .fixedSize(horizontal: false, vertical: true)
            if failed {
                Text(words.diagnosticsFileFailed)
                    .dishFont(.caption)
                    .foregroundColor(DishTheme.error)
            }
        }
    }

    private func reportAProblem() {
        navigation.send(.push(.supportReport(category: .other)))
    }

    private func askAQuestion() {
        navigation.send(.push(.supportReport(category: .question)))
    }

    private func save() {
        guard let file = diagnosticsStore.writeDiagnosticsBundle() else { return failed = true }
        failed = false
        // Where the person saved it is theirs to know; this file goes nowhere else.
        _ = mailer.save(file)
    }
}
