// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishTokens
import SwiftUI

/// Pure haptic signal for pairing completion or rejection in `PairingCard`.
enum PairingHapticSignal: Equatable {
    case none
    case success
    case error(Int)
}

/// The card a satellite's row opens into while it pairs, both paths at once
/// as on the desktops: the satellite's PIN typed into four cells over one
/// hidden digit field (a paste lands whole), and, while an operator request
/// is filed, this Mac's PIN to type on the satellite with where the request
/// stands. It reads only its state and calls only its closures.
struct PairingCard: View {
    let state: PairingCardState
    @Binding var pin: String
    let pair: () -> Void
    let cancel: () -> Void
    let newCode: () -> Void

    @Environment(\.dishTextSize) private var textSize
    @FocusState private var pinFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: DishSpace.s6) {
            Text(state.pinPrompt)
                .dishFont(.detail)
                .foregroundColor(DishTheme.muted)
            typedPin
            if let pinError = state.pinError {
                Text(pinError)
                    .dishFont(.caption)
                    .foregroundColor(DishTheme.error)
            }
            if let request = state.request {
                PairingRequestSection(request: request, newCode: newCode)
            }
            buttons
        }
        .padding(DishSpace.s6)
        .background(DishTheme.surfaceDim)
        .clipShape(RoundedRectangle(cornerRadius: DishSize.cardRadius))
        .onAppear(perform: focusPin)
        .sensoryFeedback(trigger: state.hapticSignal) { _, signal in
            switch signal {
            case .none: nil
            case .success: .success
            case .error: .error
            }
        }
    }

    /// The field is laid over the cells and draws nothing of its own: it
    /// owns the clicks, the focus, the typing and the paste, and the cells
    /// render what it holds. Its ink is clear rather than its opacity zero,
    /// because a view at zero opacity takes no clicks, and its label is
    /// empty, because a titled field draws its title as a placeholder.
    private var typedPin: some View {
        ZStack {
            PinCells(digits: state.typedCells, stroke: state.cellStroke, ink: DishTheme.onSurface)
            TextField(text: $pin, prompt: nil) { EmptyView() }
                .textFieldStyle(.plain)
                .dishFont(.numeric)
                .foregroundColor(.clear)
                .focused($pinFocused)
                .disabled(!state.fieldEnabled)
                .onSubmit(pair)
                .accessibilityLabel(state.pinFieldLabel)
                .frame(width: PinCells.width(of: state.typedCells.count, for: textSize), height: PinCells.cellHeight(for: textSize))
        }
        .frame(maxWidth: .infinity)
    }

    private var buttons: some View {
        HStack {
            Spacer()
            Button(state.cancelTitle, action: cancel)
                .buttonStyle(.bordered)
                .buttonBorderShape(.roundedRectangle(radius: DishSize.controlRadius))
            Button(action: pair) {
                if state.showsPairSpinner {
                    HStack(spacing: DishSpace.s3) {
                        DishSpinner(size: DishSize.buttonSpinner)
                        Text(state.pairTitle)
                            .foregroundColor(DishTheme.onPrimary)
                    }
                } else {
                    Text(state.pairTitle)
                        .foregroundColor(DishTheme.onPrimary)
                }
            }
            .buttonStyle(.borderedProminent)
            .tint(DishTheme.primary)
            .buttonBorderShape(.roundedRectangle(radius: DishSize.controlRadius))
            .disabled(!state.pairEnabled)
        }
    }

    private func focusPin() {
        pinFocused = true
    }
}

/// The operator request's half of the card.
private struct PairingRequestSection: View {
    let request: PairingRequestState
    let newCode: () -> Void

    private static let barWidth: CGFloat = 60

    var body: some View {
        VStack(alignment: .leading, spacing: DishSpace.s5) {
            HStack(spacing: DishSpace.s4) {
                rule
                Text(request.orWord)
                    .dishFont(.caption)
                    .foregroundColor(DishTheme.muted)
                rule
            }
            Text(request.approvePrompt)
                .dishFont(.detail)
                .foregroundColor(DishTheme.muted)
            PinCells(digits: request.clientPinCells, stroke: DishTheme.outline, ink: DishTheme.primary)
                .frame(maxWidth: .infinity)
            status
        }
    }

    private var rule: some View {
        Rectangle()
            .fill(DishTheme.outline)
            .frame(height: DishSize.hairline)
    }

    private var status: some View {
        HStack(spacing: DishSpace.s5) {
            if request.showsProgress {
                DishBar(width: Self.barWidth)
            }
            Text(request.status)
                .dishFont(.detail)
                .foregroundColor(request.statusColor)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            if let newCodeTitle = request.newCodeTitle {
                Button(newCodeTitle, action: newCode)
                    .buttonStyle(.bordered)
                    .buttonBorderShape(.roundedRectangle(radius: DishSize.controlRadius))
            }
            if let hint = request.hint {
                Text(hint)
                    .dishFont(.monoDetail)
                    .foregroundColor(DishTheme.muted)
            }
        }
    }
}
