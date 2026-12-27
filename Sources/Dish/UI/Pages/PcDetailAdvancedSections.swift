// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishEngine
import DishTokens
import SwiftUI

/// Pure view state for the `PcDetailPage` Power & Advanced card (D-98, D-99, D-101).
struct PcDetailAdvancedState: Equatable {
    let sectionTitle: String
    let protocolLabel: String
    let autoLabel: String
    let satelliteLabel: String
    let moonlightLabel: String
    let punktfunkLabel: String
    let showsProtocolPicker: Bool
    let availableProtocols: [HostProtocolKind]
    let preferredProtocol: HostProtocolKind?
    let macAddressLabel: String
    let macAddressPlaceholder: String
    let initialMacAddress: String
    let clipboardSyncLabel: String
    let clipboardSyncEnabled: Bool
    let swapCmdCtrlLabel: String
    let swapCmdCtrlEnabled: Bool
    let powerTitle: String
    let canSleep: Bool
    let sleepLabel: String
    let sleepConfirmTitle: String
    let sleepConfirmMessage: String
    let cancelLabel: String
}

/// Per-PC sparse D-103 `Stream quality` card showing inherited defaults + `Custom` badge.
struct PcDetailStreamQualityCard: View {
    let visual: StreamSettingsOverrideVisual
    let onChange: (StreamSettingsOverride) -> Void
    let onReset: () -> Void

    @State private var expanded = false

    var body: some View {
        DisclosureGroup(isExpanded: $expanded) {
            StreamSettingsOverrideForm(visual: visual, onChange: onChange, onReset: onReset)
                .padding(.top, DishSpace.s4)
        } label: {
            HStack(spacing: DishSpace.s3) {
                Text(visual.sectionTitle)
                    .dishFont(.heading)
                    .foregroundColor(DishTheme.onSurface)
                StreamInheritanceBadge(
                    text: visual.badgeText,
                    tone: visual.badgeTone,
                    fill: visual.badgeFill
                )
            }
        }
        .padding(DishSpace.s6)
        .background(RoundedRectangle(cornerRadius: DishSize.cardRadius, style: .continuous).fill(DishTheme.surface))
        .overlay(
            RoundedRectangle(cornerRadius: DishSize.cardRadius, style: .continuous)
                .strokeBorder(DishTheme.cardStroke, lineWidth: DishSize.hairline)
        )
    }
}

struct PcDetailPowerAndAdvancedCard: View {
    let state: PcDetailAdvancedState
    let onSelectProtocol: (HostProtocolKind?) -> Void
    let onSaveMacAddress: (String) -> Void
    let onToggleClipboardSync: (Bool) -> Void
    let onToggleSwapCmdCtrl: (Bool) -> Void
    let onSleepPc: () -> Void

    @State private var macDraft: String
    @State private var confirmingSleep = false

    init(
        state: PcDetailAdvancedState,
        onSelectProtocol: @escaping (HostProtocolKind?) -> Void,
        onSaveMacAddress: @escaping (String) -> Void,
        onToggleClipboardSync: @escaping (Bool) -> Void,
        onToggleSwapCmdCtrl: @escaping (Bool) -> Void,
        onSleepPc: @escaping () -> Void
    ) {
        self.state = state
        self.onSelectProtocol = onSelectProtocol
        self.onSaveMacAddress = onSaveMacAddress
        self.onToggleClipboardSync = onToggleClipboardSync
        self.onToggleSwapCmdCtrl = onToggleSwapCmdCtrl
        self.onSleepPc = onSleepPc
        _macDraft = State(initialValue: state.initialMacAddress)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: DishSpace.s5) {
            SectionHeader(title: state.sectionTitle)
            if state.showsProtocolPicker {
                Picker(state.protocolLabel, selection: protocolBinding) {
                    Text(state.autoLabel).tag(HostProtocolKind?.none)
                    ForEach(state.availableProtocols, id: \.self) { proto in
                        Text(protocolDisplayLabel(proto)).tag(Optional(proto))
                    }
                }
                .pickerStyle(.menu)
            }
            VStack(alignment: .leading, spacing: DishSpace.s2) {
                Text(state.macAddressLabel)
                    .dishFont(.detail)
                    .foregroundColor(DishTheme.muted)
                TextField(state.macAddressPlaceholder, text: $macDraft)
                    .textFieldStyle(.roundedBorder)
                    .dishFont(.monoDetail)
                    .onSubmit {
                        onSaveMacAddress(macDraft)
                    }
            }
            Toggle(state.clipboardSyncLabel, isOn: clipboardBinding)
            Toggle(state.swapCmdCtrlLabel, isOn: swapBinding)
            if state.canSleep {
                Divider().background(DishTheme.outline)
                HStack {
                    Text(state.powerTitle)
                        .dishFont(.detail)
                        .foregroundColor(DishTheme.muted)
                    Spacer(minLength: 0)
                    Button(state.sleepLabel) {
                        confirmingSleep = true
                    }
                    .buttonStyle(.bordered)
                    .buttonBorderShape(.roundedRectangle(radius: DishSize.controlRadius))
                }
            }
        }
        .padding(DishSpace.s6)
        .background(RoundedRectangle(cornerRadius: DishSize.cardRadius, style: .continuous).fill(DishTheme.surface))
        .overlay(
            RoundedRectangle(cornerRadius: DishSize.cardRadius, style: .continuous)
                .strokeBorder(DishTheme.cardStroke, lineWidth: DishSize.hairline)
        )
        .confirmationDialog(state.sleepConfirmTitle, isPresented: $confirmingSleep, titleVisibility: .visible) {
            Button(state.cancelLabel, role: .cancel) {
                confirmingSleep = false
            }
            Button(state.sleepLabel, role: .destructive) {
                confirmingSleep = false
                onSleepPc()
            }
        } message: {
            Text(state.sleepConfirmMessage)
        }
    }

    private var protocolBinding: Binding<HostProtocolKind?> {
        Binding(get: { state.preferredProtocol }, set: { onSelectProtocol($0) })
    }

    private var clipboardBinding: Binding<Bool> {
        Binding(get: { state.clipboardSyncEnabled }, set: { onToggleClipboardSync($0) })
    }

    private var swapBinding: Binding<Bool> {
        Binding(get: { state.swapCmdCtrlEnabled }, set: { onToggleSwapCmdCtrl($0) })
    }

    private func protocolDisplayLabel(_ proto: HostProtocolKind) -> String {
        switch proto {
        case .satellite: state.satelliteLabel
        case .moonlight: state.moonlightLabel
        case .punktfunk: state.punktfunkLabel
        }
    }
}
