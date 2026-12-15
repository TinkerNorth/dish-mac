// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishTokens
import SwiftUI

/// A pad Dish could read directly once the user asks: what reading it does
/// to the pad, macOS's refusal when there was one, and the ways on: Use
/// Direct, System Settings, or handing the pad back as it came.
struct DirectOfferCard: View {

    @Environment(\.openURL) private var openURL
    @Environment(\.dishTextSize) private var textSize
    let state: DirectOfferCardState
    let pick: (InputSource, String) -> Void
    let retry: (String) -> Void

    private var targetHeight: CGFloat {
        textSize == .large ? DishSize.cardTargetLarge : DishSize.target
    }

    var body: some View {
        EmptyStateCard(title: state.title, message: state.message, hint: state.hint) {
            ForEach(state.actions) { action in
                button(action)
            }
        }
    }

    @ViewBuilder
    private func button(_ action: DirectOfferAction) -> some View {
        switch action {
        case let .useDirect(title):
            prominentButton(title, action: useDirect)
        case let .openSettings(link):
            prominentButton(link.title) { open(link.url) }
        case let .tryAgain(title):
            borderedButton(title, action: retryClaim)
        case let .stopReading(title):
            borderedButton(title, action: stopReading)
        }
    }

    private func prominentButton(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .dishFont(.body)
                .foregroundColor(DishTheme.onPrimary)
        }
        .buttonStyle(.borderedProminent)
        .tint(DishTheme.primary)
        .buttonBorderShape(.roundedRectangle(radius: DishSize.controlRadius))
        .controlSize(textSize == .large ? .large : .regular)
        .frame(minHeight: targetHeight)
        .contentShape(Rectangle())
    }

    private func borderedButton(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .dishFont(.body)
        }
        .buttonStyle(.bordered)
        .buttonBorderShape(.roundedRectangle(radius: DishSize.controlRadius))
        .controlSize(textSize == .large ? .large : .regular)
        .frame(minHeight: targetHeight)
        .contentShape(Rectangle())
    }

    private func useDirect() {
        pick(.direct, state.id)
    }

    private func retryClaim() {
        retry(state.id)
    }

    /// Standard is the hand-back: macOS keeps the pad as a keyboard and mouse.
    private func stopReading() {
        pick(.standard, state.id)
    }

    private func open(_ url: URL?) {
        if let url {
            openURL(url)
        }
    }
}
