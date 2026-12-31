// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishEngine
import SwiftUI

/// Active pairing banner on `PcDetailPage`: keeps the 4-digit client PIN visible
/// while the user views this PC mid-pairing, with actions to reopen the pairing
/// overlay or cancel explicitly.
struct PcDetailActivePairingBanner: View {
    let state: PcDetailActivePairingState
    let onShowPairing: () -> Void
    let onCancel: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: DishSpace.s5) {
            HStack(spacing: DishSpace.s4) {
                VStack(alignment: .leading, spacing: DishSpace.s1) {
                    Text(state.title)
                        .dishFont(.heading)
                        .foregroundColor(DishTheme.onSurface)
                    Text(state.prompt)
                        .dishFont(.detail)
                        .foregroundColor(DishTheme.muted)
                }
                Spacer(minLength: 0)
                PinCells(digits: state.clientPinCells, stroke: DishTheme.outline, ink: DishTheme.primary)
            }
            HStack(spacing: DishSpace.s4) {
                Text(state.statusText)
                    .dishFont(.detail)
                    .foregroundColor(state.statusTone)
                Spacer(minLength: 0)
                Button(state.cancelLabel, action: onCancel)
                    .buttonStyle(.bordered)
                    .buttonBorderShape(.roundedRectangle(radius: DishSize.controlRadius))
                Button(action: onShowPairing) {
                    Text(state.showPairingLabel)
                        .foregroundColor(DishTheme.onPrimary)
                }
                .buttonStyle(.borderedProminent)
                .tint(DishTheme.primary)
                .buttonBorderShape(.roundedRectangle(radius: DishSize.controlRadius))
            }
        }
        .padding(DishSpace.s6)
        .background(RoundedRectangle(cornerRadius: DishSize.cardRadius, style: .continuous).fill(DishTheme.surface))
        .overlay(
            RoundedRectangle(cornerRadius: DishSize.cardRadius, style: .continuous)
                .strokeBorder(DishTheme.primary, lineWidth: DishSize.hairline)
        )
    }
}

/// Overview card on `PcDetailPage`: header, copyable address, inline `Edit address` toggle, and TOFU fingerprint.
struct PcDetailOverviewCard: View {
    let detail: PcDetailLoadedState
    @Binding var editingAddress: Bool
    let copyAddress: (String) -> Void
    let submitEditAddress: @MainActor (CustomConnectionProtocolChoice, String, String) async -> CustomConnectionSubmitResult

    private let words = L10n.app

    var body: some View {
        VStack(alignment: .leading, spacing: DishSpace.s5) {
            overviewHeaderRow
            if editingAddress {
                CustomConnectionFormCard(
                    initialChoice: detail.isMoonlight ? .moonlight : .satellite,
                    initialAddress: detail.address,
                    initialUdpPort: detail.udpPortText,
                    makeVisual: { choice, address, isSubmitting in
                        editAddressKitVisual(choice: choice, draftAddress: address, isSubmitting: isSubmitting, words: words)
                    },
                    submit: submitEditAddress,
                    onCancel: { editingAddress = false },
                    onSuccess: { editingAddress = false }
                )
                .onExitCommand { editingAddress = false }
            }
            Divider().background(DishTheme.outline)
            VStack(alignment: .leading, spacing: DishSpace.s2) {
                Text(detail.fingerprintLabel)
                    .dishFont(.caption)
                    .foregroundColor(DishTheme.muted)
                Text(detail.fingerprintValue)
                    .dishFont(.monoDetail, tabular: true)
                    .foregroundColor(DishTheme.onSurface)
                    .textSelection(.enabled)
            }
        }
        .padding(DishSpace.s6)
        .background(RoundedRectangle(cornerRadius: DishSize.cardRadius, style: .continuous).fill(DishTheme.surface))
        .overlay(
            RoundedRectangle(cornerRadius: DishSize.cardRadius, style: .continuous)
                .strokeBorder(DishTheme.cardStroke, lineWidth: DishSize.hairline)
        )
    }

    private var overviewHeaderRow: some View {
        HStack(spacing: DishSpace.s5) {
            if detail.isMoonlight {
                Image(systemName: "desktopcomputer")
                    .dishFont(.tileGlyph)
                    .foregroundColor(DishTheme.brandGlyph)
            } else {
                BrandIcon(kind: .satellite, state: .default, size: DishSize.glyphMd)
            }
            VStack(alignment: .leading, spacing: DishSpace.s1) {
                Text(detail.name)
                    .dishFont(.title3)
                    .foregroundColor(DishTheme.onSurface)
                addressRow
                    .draggable(detail.copyableText)
            }
            Spacer(minLength: 0)
            HStack(spacing: DishSpace.s3) {
                StatusDot(color: detail.statusTone)
                Text(detail.statusText)
                    .dishFont(.heading)
                    .foregroundColor(detail.statusTone)
                PcDetailLatencyLeaf(connectionId: detail.id, live: detail.live)
            }
        }
    }

    private var addressRow: some View {
        HStack(spacing: DishSpace.s3) {
            Text(detail.kindLabel)
                .dishFont(.caption)
                .foregroundColor(DishTheme.muted)
            Text(detail.address)
                .dishFont(.monoDetail, tabular: true)
                .foregroundColor(DishTheme.muted)
                .textSelection(.enabled)
            if detail.hasAddress {
                Button {
                    copyAddress(detail.address)
                } label: {
                    Image(systemName: "doc.on.doc")
                        .dishFont(.caption)
                        .foregroundColor(DishTheme.muted)
                        .padding(DishSpace.s1)
                }
                .buttonStyle(DishWashButtonStyle())
                .help(words.copyAddress)
                .accessibilityLabel(words.copyAddress)
            }
            if detail.canEditAddress {
                Button(detail.editAddressLabel) {
                    editingAddress.toggle()
                }
                .buttonStyle(.bordered)
                .buttonBorderShape(.roundedRectangle(radius: DishSize.tileRadius))
                .controlSize(.small)
            }
        }
    }
}

/// Slots & Active Bindings card on `PcDetailPage` with `+ Bind a controller` and Edit binding hand-off (D-88).
struct PcDetailSlotsCard: View {
    let detail: PcDetailLoadedState
    let openBinding: (String) -> Void
    let bindController: (String) -> Void
    let openSetup: () -> Void

    private let words = L10n.app

    var body: some View {
        VStack(alignment: .leading, spacing: DishSpace.s5) {
            SectionHeader(title: words.slotsUsed)
            SlotMeterView(
                yours: detail.yoursSlots,
                elsewhere: detail.elsewhereSlots,
                maxSlots: detail.maxSlots,
                accessibilityText: detail.slotsAccessibility
            )
            Text(detail.slotsSummary)
                .dishFont(.detail, tabular: true)
                .foregroundColor(DishTheme.muted)
            Divider().background(DishTheme.outline)
            HStack(spacing: DishSpace.s4) {
                SectionHeader(title: words.boundControllers)
                Spacer()
                if detail.canBindController {
                    bindActionButton
                }
            }
            if detail.boundPads.isEmpty {
                Text(detail.emptyPadsNote)
                    .dishFont(.detail)
                    .foregroundColor(DishTheme.muted)
            } else {
                ForEach(detail.boundPads) { pad in
                    boundPadRow(pad)
                }
            }
        }
        .padding(DishSpace.s6)
        .background(RoundedRectangle(cornerRadius: DishSize.cardRadius, style: .continuous).fill(DishTheme.surface))
        .overlay(
            RoundedRectangle(cornerRadius: DishSize.cardRadius, style: .continuous)
                .strokeBorder(DishTheme.cardStroke, lineWidth: DishSize.hairline)
        )
    }

    @ViewBuilder
    private var bindActionButton: some View {
        if detail.bindablePads.count == 1, let single = detail.bindablePads.first {
            Button {
                bindController(single.id)
            } label: {
                HStack(spacing: DishSpace.s2) {
                    Image(systemName: "plus")
                    Text(detail.bindControllerLabel)
                }
            }
            .buttonStyle(.bordered)
            .buttonBorderShape(.roundedRectangle(radius: DishSize.controlRadius))
        } else if detail.bindablePads.count > 1 {
            Menu {
                ForEach(detail.bindablePads) { pad in
                    Button(pad.name) {
                        bindController(pad.id)
                    }
                }
            } label: {
                HStack(spacing: DishSpace.s2) {
                    Image(systemName: "plus")
                    Text(detail.bindControllerLabel)
                }
            }
            .menuStyle(.borderedButton)
        } else {
            Button {
                openSetup()
            } label: {
                HStack(spacing: DishSpace.s2) {
                    Image(systemName: "plus")
                    Text(detail.bindControllerLabel)
                }
            }
            .buttonStyle(.bordered)
            .buttonBorderShape(.roundedRectangle(radius: DishSize.controlRadius))
        }
    }

    private func boundPadRow(_ pad: PcDetailBoundPad) -> some View {
        Button {
            openBinding(pad.id)
        } label: {
            HStack(spacing: DishSpace.s4) {
                Image(systemName: "gamecontroller.fill")
                    .foregroundColor(DishTheme.brandGlyph)
                VStack(alignment: .leading, spacing: DishSpace.s1) {
                    Text(pad.name)
                        .dishFont(.body)
                        .foregroundColor(DishTheme.onSurface)
                    Text(pad.emulatedAs)
                        .dishFont(.caption)
                        .foregroundColor(DishTheme.muted)
                }
                Spacer(minLength: 0)
                Text(pad.slotText)
                    .dishFont(.monoDetail, tabular: true)
                    .foregroundColor(DishTheme.muted)
                Image(systemName: "chevron.right")
                    .dishFont(.caption)
                    .foregroundColor(DishTheme.muted)
            }
            .padding(DishSpace.s4)
        }
        .buttonStyle(DishWashButtonStyle())
    }
}

/// Capabilities & actions cards on `PcDetailPage`.
struct PcDetailCapabilitiesCard: View {
    let capabilities: PcDetailCapabilities

    var body: some View {
        VStack(alignment: .leading, spacing: DishSpace.s4) {
            SectionHeader(title: capabilities.protocolText)
            if let backendLabel = capabilities.backendLabel,
               let backendValue = capabilities.backendValue,
               let backendTone = capabilities.backendTone
            {
                detailRow(label: backendLabel, value: backendValue, tone: backendTone)
            }
            detailRow(
                label: capabilities.mouseControlLabel,
                value: capabilities.mouseControlValue,
                tone: capabilities.mouseControlTone
            )
            detailRow(
                label: capabilities.hapticAudioLabel,
                value: capabilities.hapticAudioValue,
                tone: capabilities.hapticAudioTone
            )
        }
        .padding(DishSpace.s6)
        .background(RoundedRectangle(cornerRadius: DishSize.cardRadius, style: .continuous).fill(DishTheme.surface))
        .overlay(
            RoundedRectangle(cornerRadius: DishSize.cardRadius, style: .continuous)
                .strokeBorder(DishTheme.cardStroke, lineWidth: DishSize.hairline)
        )
    }

    private func detailRow(label: String, value: String, tone: Color) -> some View {
        HStack {
            Text(label)
                .dishFont(.detail)
                .foregroundColor(DishTheme.muted)
            Spacer(minLength: DishSpace.s4)
            Text(value)
                .dishFont(.body)
                .foregroundColor(tone)
        }
    }
}

struct PcDetailActionsBar: View {
    let detail: PcDetailLoadedState
    let onPrimary: () -> Void
    let onDisconnect: () -> Void
    let onForget: () -> Void

    var body: some View {
        HStack(spacing: DishSpace.s4) {
            if let label = detail.primaryLabel {
                if detail.primaryProminent {
                    Button(label, action: onPrimary)
                        .buttonStyle(.borderedProminent)
                        .tint(DishTheme.primary)
                        .buttonBorderShape(.roundedRectangle(radius: DishSize.tileRadius))
                } else {
                    Button(label, action: onPrimary)
                        .buttonStyle(.bordered)
                        .buttonBorderShape(.roundedRectangle(radius: DishSize.tileRadius))
                }
            }
            if detail.canDisconnect {
                Button(detail.disconnectLabel, action: onDisconnect)
                    .buttonStyle(.bordered)
                    .buttonBorderShape(.roundedRectangle(radius: DishSize.tileRadius))
                if let note = detail.disconnectNote {
                    Text(note)
                        .dishFont(.caption)
                        .foregroundColor(DishTheme.muted)
                }
            }
            Spacer(minLength: 0)
            if detail.canForget {
                Button(detail.forgetLabel, role: .destructive, action: onForget)
                    .buttonStyle(.bordered)
                    .buttonBorderShape(.roundedRectangle(radius: DishSize.tileRadius))
            }
        }
    }
}
