// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishEngine
import SwiftUI

/// Settings in canonical 10-section order (D-72, D-103):
/// 1. This device · 2. Appearance · 3. Streaming · 4. Forwarded features ·
/// 5. Power and screen · 6. Platform and input · 7. Updates and controller database ·
/// 8. Setup and help · 9. Diagnostics and support · 10. About and Support Dish (Support Dish last).
struct SettingsPage: View {

    @Environment(SettingsStore.self) var settingsStore
    @Environment(NavigationStore.self) var navigation

    private var state: SettingsPageState {
        settingsPageState(facts: settingsStore.pageFacts)
    }

    var body: some View {
        let state = state
        ScrollView {
            TwoColumnLayout(
                breakpoint: DishSize.wideBreakpoint,
                leading: Self.leftColumn,
                spacing: DishSpace.page,
                singleColumnMaxWidth: DishSize.contentMaxReading,
                maxGridWidth: DishSize.contentMaxGrid,
                horizontalPadding: DishSpace.page
            ) {
                ThisDeviceSection(state: state)
                AppearanceSection(state: state)
                StreamingSection(state: state)
                ForwardedFeaturesSection(state: state)
                PowerAndScreenSection(state: state)
                PlatformAndInputSection(state: state)
                UpdatesAndControllerDbSection(state: state)
                SetupAndHelpSection(state: state, openSetup: openSetup, push: push)
                DiagnosticsAndSupportSection(state: state, push: push)
                AboutAndSupportDishSection(state: state, push: push)
            }
            .padding(.top, DishSpace.page)
            .padding(.bottom, DishSize.floatingClearance)
        }
        .onAppear { settingsStore.pageAppeared(.settings) }
        .onDisappear { settingsStore.pageDisappeared(.settings) }
    }

    /// Sections 1–5 on the left, 6–10 on the right at wide widths.
    private static let leftColumn = 5

    private func push(_ page: Page) {
        navigation.send(.push(page))
    }

    private func openSetup() {
        navigation.send(.openSetup(seedSlotId: nil))
    }
}

/// A section: its eyebrow over its rows.
struct SettingsSection<Content: View>: View {
    let title: String
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: DishSpace.s4) {
            SectionHeader(title: title)
            content()
        }
    }
}

/// A footnote under a section's rows.
struct SettingsFootnote: View {
    let text: String

    var body: some View {
        Text(text)
            .dishFont(.caption)
            .foregroundColor(DishTheme.muted)
            .fixedSize(horizontal: false, vertical: true)
    }
}
