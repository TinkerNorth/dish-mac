// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import SwiftUI

/// Pure visual configuration rendered by `CustomConnectionFormCard` & `CustomConnectionOverlay`.
struct CustomConnectionFormVisual: Equatable {
    let title: String
    let protocolLabel: String
    let satelliteLabel: String
    let moonlightLabel: String
    let addressLabel: String
    let addressPlaceholder: String
    let defaultPortHint: String
    let advancedTitle: String
    let udpPortLabel: String
    let udpPortPlaceholder: String
    let connectLabel: String
    let cancelLabel: String
    let canSubmit: Bool
    let showsUdpSection: Bool
    let isSubmitting: Bool
}

/// Pure Kit visual form without domain imports (ImportBoundariesTests).
struct CustomConnectionFormCard: View {

    let initialIsMoonlight: Bool
    let makeVisual: (_ isMoonlight: Bool, _ address: String, _ isSubmitting: Bool) -> CustomConnectionFormVisual
    let submit: @MainActor (_ isMoonlight: Bool, _ address: String, _ udpPort: String) async -> String?
    let onCancel: () -> Void
    var onSuccess: (() -> Void)?

    @State private var isMoonlight: Bool
    @State private var address = ""
    @State private var udpPort = ""
    @State private var advancedExpanded = false
    @State private var isSubmitting = false
    @State private var errorMessage: String?

    init(
        initialIsMoonlight: Bool = false,
        makeVisual: @escaping (_ isMoonlight: Bool, _ address: String, _ isSubmitting: Bool) -> CustomConnectionFormVisual,
        submit: @escaping @MainActor (_ isMoonlight: Bool, _ address: String, _ udpPort: String) async -> String?,
        onCancel: @escaping () -> Void,
        onSuccess: (() -> Void)? = nil
    ) {
        self.initialIsMoonlight = initialIsMoonlight
        self.makeVisual = makeVisual
        self.submit = submit
        self.onCancel = onCancel
        self.onSuccess = onSuccess
        _isMoonlight = State(initialValue: initialIsMoonlight)
    }

    private var visual: CustomConnectionFormVisual {
        makeVisual(isMoonlight, address, isSubmitting)
    }

    var body: some View {
        CustomConnectionFormBody(
            visual: visual,
            isMoonlight: $isMoonlight,
            address: $address,
            udpPort: $udpPort,
            advancedExpanded: $advancedExpanded,
            errorMessage: errorMessage,
            dismissError: { errorMessage = nil },
            onCancel: onCancel,
            onSubmit: handleSubmit
        )
        .padding(DishSpace.s6)
        .background(DishTheme.surface)
        .clipShape(RoundedRectangle(cornerRadius: DishSize.cardRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: DishSize.cardRadius, style: .continuous)
                .strokeBorder(DishTheme.cardStroke, lineWidth: DishSize.hairline)
        )
    }

    private func handleSubmit() {
        isSubmitting = true
        errorMessage = nil
        let pickedMoonlight = isMoonlight
        let typedAddress = address
        let typedUdp = udpPort
        Task { @MainActor in
            let err = await submit(pickedMoonlight, typedAddress, typedUdp)
            isSubmitting = false
            if let err {
                errorMessage = err
            } else {
                onSuccess?()
            }
        }
    }
}

/// Modal-free Custom connection overlay card over `DishTheme.scrim` (`ShellView`, D-80 / D-83).
struct CustomConnectionOverlay: View {

    let initialIsMoonlight: Bool
    let makeVisual: (_ isMoonlight: Bool, _ address: String, _ isSubmitting: Bool) -> CustomConnectionFormVisual
    let submit: @MainActor (_ isMoonlight: Bool, _ address: String, _ udpPort: String) async -> String?
    let onCancel: () -> Void

    @State private var isMoonlight: Bool
    @State private var address = ""
    @State private var udpPort = ""
    @State private var advancedExpanded = false
    @State private var isSubmitting = false
    @State private var errorMessage: String?

    init(
        initialIsMoonlight: Bool = false,
        makeVisual: @escaping (_ isMoonlight: Bool, _ address: String, _ isSubmitting: Bool) -> CustomConnectionFormVisual,
        submit: @escaping @MainActor (_ isMoonlight: Bool, _ address: String, _ udpPort: String) async -> String?,
        onCancel: @escaping () -> Void
    ) {
        self.initialIsMoonlight = initialIsMoonlight
        self.makeVisual = makeVisual
        self.submit = submit
        self.onCancel = onCancel
        _isMoonlight = State(initialValue: initialIsMoonlight)
    }

    private var visual: CustomConnectionFormVisual {
        makeVisual(isMoonlight, address, isSubmitting)
    }

    var body: some View {
        ZStack {
            DishTheme.scrim
            ViewThatFits(in: .vertical) {
                card(scrollable: false)
                card(scrollable: true)
            }
            .padding(DishSpace.page)
        }
    }

    private func card(scrollable: Bool) -> some View {
        VStack(alignment: .leading, spacing: DishSpace.s5) {
            if scrollable {
                ScrollView {
                    formContent
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            } else {
                formContent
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

    private var formContent: some View {
        CustomConnectionFormBody(
            visual: visual,
            isMoonlight: $isMoonlight,
            address: $address,
            udpPort: $udpPort,
            advancedExpanded: $advancedExpanded,
            errorMessage: errorMessage,
            dismissError: { errorMessage = nil },
            onCancel: onCancel,
            onSubmit: handleSubmit
        )
    }

    private func handleSubmit() {
        isSubmitting = true
        errorMessage = nil
        let pickedMoonlight = isMoonlight
        let typedAddress = address
        let typedUdp = udpPort
        Task { @MainActor in
            let err = await submit(pickedMoonlight, typedAddress, typedUdp)
            isSubmitting = false
            if let err {
                errorMessage = err
            }
        }
    }
}

private struct CustomConnectionFormBody: View {
    let visual: CustomConnectionFormVisual
    @Binding var isMoonlight: Bool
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

            Picker(visual.protocolLabel, selection: $isMoonlight) {
                Text(visual.satelliteLabel).tag(false)
                Text(visual.moonlightLabel).tag(true)
            }
            .pickerStyle(.segmented)
            .disabled(visual.isSubmitting)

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

            if visual.showsUdpSection {
                DisclosureGroup(visual.advancedTitle, isExpanded: $advancedExpanded) {
                    VStack(alignment: .leading, spacing: DishSpace.s2) {
                        Text(visual.udpPortLabel)
                            .dishFont(.detail)
                            .foregroundColor(DishTheme.muted)
                        TextField(visual.udpPortPlaceholder, text: $udpPort)
                            .textFieldStyle(.roundedBorder)
                            .dishFont(.monoDetail)
                            .disabled(visual.isSubmitting)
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
                    .buttonStyle(DishOutlinedButtonStyle())
                    .disabled(visual.isSubmitting)
                Button(action: onSubmit) {
                    HStack(spacing: DishSpace.s2) {
                        if visual.isSubmitting {
                            ProgressView()
                                .controlSize(.small)
                        }
                        Text(visual.connectLabel)
                    }
                }
                .buttonStyle(.borderedProminent)
                .tint(DishTheme.primary)
                .disabled(!visual.canSubmit)
            }
        }
    }
}
