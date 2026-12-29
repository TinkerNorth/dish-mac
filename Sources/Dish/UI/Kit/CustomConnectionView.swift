// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import SwiftUI

enum CustomConnectionSubmitResult: Equatable {
    case succeeded
    case cancelled
    case failed(String)
}

/// Pure Kit protocol choice for the collapsed `Advanced` disclosure inside
/// Custom connection (D-98: zero upfront protocol picker).
enum CustomConnectionProtocolChoice: Int, CaseIterable, Hashable {
    case auto = 0
    case satellite = 1
    case moonlight = 2
    case punktfunk = 3
}

/// Pure visual configuration rendered by `CustomConnectionFormCard` & `CustomConnectionOverlay`.
struct CustomConnectionFormVisual: Equatable {
    let title: String
    let protocolLabel: String
    let autoLabel: String
    let satelliteLabel: String
    let moonlightLabel: String
    let punktfunkLabel: String
    let addressLabel: String
    let addressPlaceholder: String
    let defaultPortHint: String
    let advancedTitle: String
    let udpPortLabel: String
    let udpPortPlaceholder: String
    let connectLabel: String
    let cancelLabel: String
    let canSubmit: Bool
    let canCancel: Bool
    let showsUdpSection: Bool
    let isSubmitting: Bool
    var protocolLocked = false
}

/// Pure Kit visual form without domain imports (ImportBoundariesTests).
struct CustomConnectionFormCard: View {

    typealias MakeVisual = (
        _ choice: CustomConnectionProtocolChoice,
        _ address: String,
        _ isSubmitting: Bool
    ) -> CustomConnectionFormVisual
    typealias SubmitAction = @MainActor (
        _ choice: CustomConnectionProtocolChoice,
        _ address: String,
        _ udpPort: String
    ) async -> CustomConnectionSubmitResult

    let initialChoice: CustomConnectionProtocolChoice
    var initialAddress = ""
    var initialUdpPort = ""
    let makeVisual: MakeVisual
    let submit: SubmitAction
    let onCancel: () -> Void
    var onSuccess: (() -> Void)?

    var body: some View {
        CustomConnectionFormSession(
            initialChoice: initialChoice,
            initialAddress: initialAddress,
            initialUdpPort: initialUdpPort,
            makeVisual: makeVisual,
            submit: submit,
            onCancel: onCancel,
            onSuccess: onSuccess
        )
        .padding(DishSpace.s6)
        .background(DishTheme.surface)
        .clipShape(RoundedRectangle(cornerRadius: DishSize.cardRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: DishSize.cardRadius, style: .continuous)
                .strokeBorder(DishTheme.cardStroke, lineWidth: DishSize.hairline)
        )
    }
}

/// Modal-free Custom connection overlay card over `DishTheme.scrim` (`ShellView`, D-80 / D-83 / D-98).
struct CustomConnectionOverlay: View {

    let initialChoice: CustomConnectionProtocolChoice
    var initialAddress = ""
    var initialUdpPort = ""
    let makeVisual: CustomConnectionFormCard.MakeVisual
    let submit: CustomConnectionFormCard.SubmitAction
    let onCancel: () -> Void

    var body: some View {
        ZStack {
            DishTheme.scrim
            ViewThatFits(in: .vertical) {
                card(scrollable: false)
                card(scrollable: true)
            }
            .padding(DishSpace.page)
        }
        .onExitCommand(perform: onCancel)
    }

    private func card(scrollable: Bool) -> some View {
        VStack(alignment: .leading, spacing: DishSpace.s5) {
            if scrollable {
                ScrollView {
                    session
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            } else {
                session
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

    private var session: some View {
        CustomConnectionFormSession(
            initialChoice: initialChoice,
            initialAddress: initialAddress,
            initialUdpPort: initialUdpPort,
            makeVisual: makeVisual,
            submit: submit,
            onCancel: onCancel,
            onSuccess: nil
        )
    }
}

private struct PendingCustomSubmission: Equatable {
    let nonce: Int
    let choice: CustomConnectionProtocolChoice
    let address: String
    let udpPort: String
}

private struct CustomConnectionFormSession: View {
    let initialChoice: CustomConnectionProtocolChoice
    let makeVisual: CustomConnectionFormCard.MakeVisual
    let submit: CustomConnectionFormCard.SubmitAction
    let onCancel: () -> Void
    let onSuccess: (() -> Void)?

    @State private var choice: CustomConnectionProtocolChoice
    @State private var address: String
    @State private var udpPort: String
    @State private var advancedExpanded: Bool
    @State private var isSubmitting = false
    @State private var errorMessage: String?
    @State private var submissionNonce = 0
    @State private var pendingSubmission: PendingCustomSubmission?

    init(
        initialChoice: CustomConnectionProtocolChoice,
        initialAddress: String = "",
        initialUdpPort: String = "",
        makeVisual: @escaping CustomConnectionFormCard.MakeVisual,
        submit: @escaping @MainActor (_ choice: CustomConnectionProtocolChoice, _ address: String, _ udpPort: String) async
            -> CustomConnectionSubmitResult,
        onCancel: @escaping () -> Void,
        onSuccess: (() -> Void)?
    ) {
        self.initialChoice = initialChoice
        self.makeVisual = makeVisual
        self.submit = submit
        self.onCancel = onCancel
        self.onSuccess = onSuccess
        _choice = State(initialValue: initialChoice)
        _address = State(initialValue: initialAddress)
        _udpPort = State(initialValue: initialUdpPort)
        _advancedExpanded = State(initialValue: !initialUdpPort.isEmpty)
    }

    private var visual: CustomConnectionFormVisual {
        makeVisual(choice, address, isSubmitting)
    }

    var body: some View {
        CustomConnectionFormBody(
            visual: visual,
            choice: $choice,
            address: $address,
            udpPort: $udpPort,
            advancedExpanded: $advancedExpanded,
            errorMessage: errorMessage,
            dismissError: { errorMessage = nil },
            onCancel: handleCancel,
            onSubmit: handleSubmit
        )
        .task(id: pendingSubmission) {
            await runPendingSubmission()
        }
    }

    private func handleCancel() {
        pendingSubmission = nil
        isSubmitting = false
        onCancel()
    }

    private func handleSubmit() {
        isSubmitting = true
        errorMessage = nil
        submissionNonce += 1
        pendingSubmission = PendingCustomSubmission(
            nonce: submissionNonce,
            choice: choice,
            address: address,
            udpPort: udpPort
        )
    }

    @MainActor
    private func runPendingSubmission() async {
        guard let request = pendingSubmission else { return }
        let result = await submit(request.choice, request.address, request.udpPort)
        guard !Task.isCancelled, pendingSubmission?.nonce == request.nonce else { return }
        isSubmitting = false
        pendingSubmission = nil
        switch result {
        case .succeeded:
            onSuccess?()
        case .cancelled:
            break
        case let .failed(err):
            errorMessage = err
        }
    }
}

private struct CustomConnectionFormBody: View {
    let visual: CustomConnectionFormVisual
    @Binding var choice: CustomConnectionProtocolChoice
    @Binding var address: String
    @Binding var udpPort: String
    @Binding var advancedExpanded: Bool
    let errorMessage: String?
    let dismissError: () -> Void
    let onCancel: () -> Void
    let onSubmit: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: DishSpace.s5) {
            Text(visual.title)
                .dishFont(.title3)
                .foregroundColor(DishTheme.onSurface)

            VStack(alignment: .leading, spacing: DishSpace.s2) {
                Text(visual.addressLabel)
                    .dishFont(.detail)
                    .foregroundColor(DishTheme.muted)
                TextField(visual.addressPlaceholder, text: $address)
                    .textFieldStyle(.roundedBorder)
                    .dishFont(.monoDetail)
                    .disabled(visual.isSubmitting)
                    .onSubmit {
                        if visual.canSubmit {
                            onSubmit()
                        }
                    }
                Text(visual.defaultPortHint)
                    .dishFont(.caption)
                    .foregroundColor(DishTheme.muted)
            }

            if !visual.protocolLocked || visual.showsUdpSection {
                DisclosureGroup(visual.advancedTitle, isExpanded: $advancedExpanded) {
                    VStack(alignment: .leading, spacing: DishSpace.s4) {
                        if !visual.protocolLocked {
                            Picker(visual.protocolLabel, selection: $choice) {
                                Text(visual.autoLabel).tag(CustomConnectionProtocolChoice.auto)
                                Text(visual.satelliteLabel).tag(CustomConnectionProtocolChoice.satellite)
                                Text(visual.moonlightLabel).tag(CustomConnectionProtocolChoice.moonlight)
                                Text(visual.punktfunkLabel).tag(CustomConnectionProtocolChoice.punktfunk)
                            }
                            .pickerStyle(.menu)
                            .disabled(visual.isSubmitting)
                        }
                        if visual.showsUdpSection {
                            VStack(alignment: .leading, spacing: DishSpace.s2) {
                                Text(visual.udpPortLabel)
                                    .dishFont(.detail)
                                    .foregroundColor(DishTheme.muted)
                                TextField(visual.udpPortPlaceholder, text: $udpPort)
                                    .textFieldStyle(.roundedBorder)
                                    .dishFont(.monoDetail)
                                    .disabled(visual.isSubmitting)
                            }
                        }
                    }
                    .padding(.top, DishSpace.s2)
                }
                .dishFont(.detail)
                .foregroundColor(DishTheme.muted)
            }

            if let errorMessage {
                ErrorBanner(message: errorMessage, onDismiss: dismissError)
            }

            HStack(spacing: DishSpace.s4) {
                Spacer()
                Button(visual.cancelLabel, action: onCancel)
                    .buttonStyle(.bordered)
                    .buttonBorderShape(.roundedRectangle(radius: DishSize.controlRadius))
                    .disabled(!visual.canCancel)
                    .keyboardShortcut(.cancelAction)
                Button(action: onSubmit) {
                    HStack(spacing: DishSpace.s2) {
                        if visual.isSubmitting {
                            ProgressView()
                                .controlSize(.small)
                        }
                        Text(visual.connectLabel)
                            .foregroundColor(DishTheme.onPrimary)
                    }
                }
                .buttonStyle(.borderedProminent)
                .tint(DishTheme.primary)
                .buttonBorderShape(.roundedRectangle(radius: DishSize.controlRadius))
                .disabled(!visual.canSubmit)
            }
        }
    }
}
