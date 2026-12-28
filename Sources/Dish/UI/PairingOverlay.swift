// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishEngine
import SwiftUI

/// Shell-owned modal-free Satellite pairing overlay over `DishTheme.scrim`.
/// Stays mounted above whichever destination or pushed page the user is on so
/// pairing never forces navigation or drops its 4-digit code.
struct PairingOverlay: View {

    let title: String
    let closeHelp: String
    let openPairing: OpenPairing
    let onHide: () -> Void

    var body: some View {
        ZStack {
            DishTheme.scrim
            ViewThatFits(in: .vertical) {
                card(scrollable: false)
                card(scrollable: true)
            }
            .padding(DishSpace.page)
        }
        .onExitCommand(perform: onHide)
    }

    private func card(scrollable: Bool) -> some View {
        VStack(alignment: .leading, spacing: DishSpace.s5) {
            HStack(spacing: DishSpace.s4) {
                Text(title)
                    .dishFont(.title3)
                    .foregroundColor(DishTheme.onSurface)
                    .lineLimit(1)
                Spacer(minLength: 0)
                Button(action: onHide) {
                    Image(systemName: "xmark")
                        .dishFont(.detail)
                        .foregroundColor(DishTheme.muted)
                        .frame(width: DishSize.target, height: DishSize.target)
                }
                .buttonStyle(DishWashButtonStyle(cornerRadius: DishSize.controlRadius))
                .help(closeHelp)
                .accessibilityLabel(closeHelp)
            }
            if scrollable {
                ScrollView {
                    PairingCardHost(server: openPairing.server, attempt: openPairing.attempt)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            } else {
                PairingCardHost(server: openPairing.server, attempt: openPairing.attempt)
            }
        }
        .padding(DishSpace.s8)
        .frame(minWidth: DishSize.overlayWidth, maxWidth: DishSize.sheetMaxWidth, alignment: .leading)
        .background(DishTheme.surface)
        .clipShape(RoundedRectangle(cornerRadius: DishSize.cardRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: DishSize.cardRadius, style: .continuous)
                .strokeBorder(DishTheme.cardStroke, lineWidth: DishSize.hairline)
        )
    }
}

/// Shell-owned modal-free Moonlight PIN overlay over `DishTheme.scrim`.
/// Pressing Esc or the top-right close button minimizes without cancelling pairing (M-16).
struct MoonlightPinOverlay: View {

    let title: String
    let closeHelp: String
    let state: MoonlightPinCardState
    let onHide: () -> Void
    let cancel: () -> Void
    let newCode: () -> Void

    var body: some View {
        ZStack {
            DishTheme.scrim
            VStack(alignment: .leading, spacing: DishSpace.s5) {
                HStack(spacing: DishSpace.s4) {
                    Text(title)
                        .dishFont(.title3)
                        .foregroundColor(DishTheme.onSurface)
                        .lineLimit(1)
                    Spacer(minLength: 0)
                    Button(action: onHide) {
                        Image(systemName: "xmark")
                            .dishFont(.detail)
                            .foregroundColor(DishTheme.muted)
                            .frame(width: DishSize.target, height: DishSize.target)
                    }
                    .buttonStyle(DishWashButtonStyle(cornerRadius: DishSize.controlRadius))
                    .help(closeHelp)
                    .accessibilityLabel(closeHelp)
                }
                MoonlightPinCard(state: state, cancel: cancel, newCode: newCode)
            }
            .padding(DishSpace.s8)
            .frame(minWidth: DishSize.overlayWidth, maxWidth: DishSize.sheetMaxWidth, alignment: .leading)
            .background(DishTheme.surface)
            .clipShape(RoundedRectangle(cornerRadius: DishSize.cardRadius, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: DishSize.cardRadius, style: .continuous)
                    .strokeBorder(DishTheme.cardStroke, lineWidth: DishSize.hairline)
            )
            .padding(DishSpace.page)
        }
        .onExitCommand(perform: onHide)
    }
}
