// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import SwiftUI

/// The first-run welcome, over the whole window and not a sheet: the
/// desktops' four pages, their dots, and Back / Skip / Next, Finish on the
/// last. Esc is Skip; both Skip and Finish complete the welcome, and Finish
/// goes on into the setup walk.
struct WelcomeView: View {

    @Environment(NavigationStore.self) var navigation
    @Environment(\.openURL) private var openURL
    @State private var page = 0

    private var state: WelcomeState {
        welcomeState(page: page)
    }

    var body: some View {
        let state = state
        VStack(spacing: 0) {
            GeometryReader { geo in
                ScrollView {
                    hero(state)
                        .frame(maxWidth: DishSize.welcomeColumn)
                        .padding(DishSpace.page)
                        .frame(maxWidth: .infinity, minHeight: geo.size.height)
                }
            }
            VStack(spacing: DishSpace.s6) {
                StepPips(pips: state.dots)
                bar(state)
            }
            .frame(maxWidth: DishSize.contentMaxReading)
            .padding(.horizontal, DishSpace.page)
            .padding(.vertical, DishSpace.s8)
            .frame(maxWidth: .infinity)
        }
        .background(DishTheme.background.ignoresSafeArea())
        .onExitCommand(perform: skip)
    }

    private func hero(_ state: WelcomeState) -> some View {
        VStack(spacing: DishSpace.s8) {
            if state.showsMark {
                BrandIcon(kind: .dish, state: .default, size: DishSize.welcomeMark)
            }
            SectionHeader(title: state.eyebrow)
            Text(state.title)
                .dishFont(.title)
                .foregroundColor(DishTheme.onSurface)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            Text(state.body)
                .dishFont(.body)
                .foregroundColor(DishTheme.muted)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            if let download = state.download {
                Button(download.title) { open(download.url) }
                    .buttonStyle(.bordered)
                    .buttonBorderShape(.roundedRectangle(radius: DishSize.controlRadius))
            }
        }
    }

    private func bar(_ state: WelcomeState) -> some View {
        HStack(spacing: DishSpace.s4) {
            if let back = state.back {
                Button(back, action: goBack)
                    .buttonStyle(.bordered)
                    .buttonBorderShape(.roundedRectangle(radius: DishSize.controlRadius))
            }
            Spacer()
            Button(state.skip, action: skip)
                .buttonStyle(.bordered)
                .buttonBorderShape(.roundedRectangle(radius: DishSize.controlRadius))
                .keyboardShortcut(.cancelAction)
            Button(action: primary) {
                Text(state.primary)
                    .foregroundColor(DishTheme.onPrimary)
            }
            .buttonStyle(.borderedProminent)
            .tint(DishTheme.primary)
            .buttonBorderShape(.roundedRectangle(radius: DishSize.controlRadius))
            .keyboardShortcut(.defaultAction)
        }
    }

    private func goBack() {
        if let previous = state.previousPage {
            page = previous
        }
    }

    /// Next turns the page; on the last page it is Finish.
    private func primary() {
        guard let next = state.nextPage else { return navigation.send(.welcome(.finish)) }
        page = next
    }

    private func skip() {
        navigation.send(.welcome(.skip))
    }

    private func open(_ url: URL?) {
        if let url {
            openURL(url)
        }
    }
}
