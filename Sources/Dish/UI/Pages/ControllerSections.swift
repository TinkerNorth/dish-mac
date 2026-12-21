// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishEngine
import SwiftUI

/// Identity header shared by `ControllerPage` and `EditBindingPage`.
struct ControllerIdentityHeader: View {
    let name: String
    let detailLine: String
    let batteryText: String?

    var body: some View {
        HStack(spacing: DishSpace.s5) {
            Image(systemName: "gamecontroller.fill")
                .dishFont(.tileGlyph)
                .foregroundColor(DishTheme.brandGlyph)
            VStack(alignment: .leading, spacing: DishSpace.s1) {
                Text(name)
                    .dishFont(.title3)
                    .foregroundColor(DishTheme.onSurface)
                Text(detailLine)
                    .dishFont(.caption)
                    .foregroundColor(DishTheme.muted)
            }
            Spacer(minLength: 0)
            if let battery = batteryText {
                Text(battery)
                    .dishFont(.monoDetail, tabular: true)
                    .foregroundColor(DishTheme.muted)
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

/// Identity header on `EditBindingPage` with a direct `Controller settings ›` link.
struct EditBindingIdentityHeader: View {
    let detail: EditBindingLoadedState
    let openControllerSettings: () -> Void

    var body: some View {
        HStack(spacing: DishSpace.s5) {
            Image(systemName: "gamecontroller.fill")
                .dishFont(.tileGlyph)
                .foregroundColor(DishTheme.brandGlyph)
            VStack(alignment: .leading, spacing: DishSpace.s1) {
                Text(detail.name)
                    .dishFont(.title3)
                    .foregroundColor(DishTheme.onSurface)
                Text(detail.detailLine)
                    .dishFont(.caption)
                    .foregroundColor(DishTheme.muted)
            }
            Spacer(minLength: DishSpace.s4)
            if let battery = detail.batteryText {
                Text(battery)
                    .dishFont(.monoDetail, tabular: true)
                    .foregroundColor(DishTheme.muted)
            }
            Button(action: openControllerSettings) {
                HStack(spacing: DishSpace.s2) {
                    Text(detail.controllerSettingsLabel)
                    Image(systemName: "chevron.right")
                        .dishFont(.caption)
                }
            }
            .buttonStyle(.bordered)
            .buttonBorderShape(.roundedRectangle(radius: DishSize.controlRadius))
        }
        .padding(DishSpace.s6)
        .background(RoundedRectangle(cornerRadius: DishSize.cardRadius, style: .continuous).fill(DishTheme.surface))
        .overlay(
            RoundedRectangle(cornerRadius: DishSize.cardRadius, style: .continuous)
                .strokeBorder(DishTheme.cardStroke, lineWidth: DishSize.hairline)
        )
    }
}

/// Top Binding hand-off card on `ControllerPage` (`Streaming · <PC>` + `Open binding ›`, or `Not bound` + filled `Bind`).
struct ControllerBindingHandOffCard: View {
    let binding: ControllerBindingSummary
    let openBinding: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: DishSpace.s4) {
            SectionHeader(title: binding.sectionTitle)
            HStack(spacing: DishSpace.s4) {
                VStack(alignment: .leading, spacing: DishSpace.s1) {
                    HStack(spacing: DishSpace.s3) {
                        if binding.hasLiveDot {
                            StatusDot(color: DishTheme.success)
                        }
                        Text(binding.statusText)
                            .dishFont(.body)
                            .foregroundColor(binding.statusTone)
                    }
                    if let emulated = binding.emulatedAs {
                        Text(emulated)
                            .dishFont(.caption)
                            .foregroundColor(DishTheme.muted)
                    }
                }
                Spacer(minLength: DishSpace.s4)
                if binding.canAct {
                    actionButton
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
    private var actionButton: some View {
        if binding.actionProminent {
            Button(action: openBinding) {
                Text(binding.actionLabel)
                    .foregroundColor(DishTheme.onPrimary)
            }
            .buttonStyle(.borderedProminent)
            .tint(DishTheme.primary)
            .buttonBorderShape(.roundedRectangle(radius: DishSize.controlRadius))
        } else {
            Button(action: openBinding) {
                HStack(spacing: DishSpace.s2) {
                    Text(binding.actionLabel)
                    Image(systemName: "chevron.right")
                        .dishFont(.caption)
                }
            }
            .buttonStyle(.bordered)
            .buttonBorderShape(.roundedRectangle(radius: DishSize.controlRadius))
        }
    }
}

/// Selectable `Emulate as` card list with active outline/fill, checkmark, and
/// D-005 `"Last used on <PC>"` badge (D-82, D-88).
struct EmulateSelectionSection: View {
    let state: EmulateSelectionState
    let selectType: (Int?) -> Void

    var body: some View {
        BindingSection(title: state.title) {
            ForEach(state.options) { option in
                EmulateOptionCard(option: option) {
                    selectType(option.id)
                }
            }
            if !state.detail.isEmpty {
                Text(state.detail)
                    .dishFont(.caption)
                    .foregroundColor(DishTheme.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

private struct EmulateOptionCard: View {
    let option: EmulateOptionRow
    let select: () -> Void

    var body: some View {
        Button(action: select) {
            HStack(spacing: DishSpace.s4) {
                Text(option.label)
                    .dishFont(.body)
                    .foregroundColor(DishTheme.onSurface)
                if let badge = option.badge {
                    Text(badge)
                        .dishFont(.caption)
                        .foregroundColor(DishTheme.primary)
                        .padding(.horizontal, DishSpace.s3)
                        .padding(.vertical, DishSpace.s1)
                        .background(DishTheme.chipFill)
                        .clipShape(RoundedRectangle(cornerRadius: DishSize.chipRadius, style: .continuous))
                }
                Spacer(minLength: DishSpace.s4)
                Image(systemName: option.checkmarkGlyph)
                    .dishFont(.heading)
                    .foregroundColor(option.checkmarkColor)
                    .frame(width: DishSize.glyphMd, alignment: .center)
            }
            .padding(DishSpace.s4)
            .background(option.fillColor)
            .overlay(
                RoundedRectangle(cornerRadius: DishSize.tileRadius, style: .continuous)
                    .strokeBorder(option.borderColor, lineWidth: option.borderWidth)
            )
            .clipShape(RoundedRectangle(cornerRadius: DishSize.tileRadius, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(DishWashButtonStyle())
    }
}

/// Live 12-feature F1–F3 `What reaches your game` capability matrix card with inline quick-fixes (D-88).
struct ControllerMatrixCard: View {
    let title: String
    let summary: String
    let rows: [FeatureMatrixRow]
    var onQuickFix: ((FeatureQuickFix) -> Void)?

    var body: some View {
        VStack(alignment: .leading, spacing: DishSpace.s3) {
            HStack {
                SectionHeader(title: title)
                Spacer()
                Text(summary)
                    .dishFont(.monoDetail, tabular: true)
                    .foregroundColor(DishTheme.muted)
            }
            ForEach(rows) { row in
                HStack(spacing: DishSpace.s3) {
                    Text(row.label)
                        .dishFont(.detail)
                        .foregroundColor(DishTheme.onSurface)
                    Spacer(minLength: DishSpace.s3)
                    Text(row.verdict)
                        .dishFont(.caption)
                        .foregroundColor(row.color)
                    if let quickFix = row.quickFix, let label = row.quickFixLabel, let onQuickFix {
                        Button(label) {
                            onQuickFix(quickFix)
                        }
                        .buttonStyle(.bordered)
                        .buttonBorderShape(.roundedRectangle(radius: DishSize.tileRadius))
                        .controlSize(.small)
                    }
                }
                .help(row.help)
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

/// Immediate-apply per-controller switches (including per-controller Light bar),
/// hardware capabilities summary, tuning tools, and offline Forget controller (D-88).
struct ThisControllerSection: View {
    let sectionTitle: String
    let detail: ControllerDetailLoadedState
    let setSwitch: (SlotSwitch, Bool) -> Void
    let setTouchpad: (TouchpadPick) -> Void
    let setLightbar: (LightbarMode) -> Void
    let goToSettings: () -> Void
    let openDeadZones: () -> Void
    let openInspector: () -> Void
    let openCheckButtons: () -> Void
    let openHelpSupport: (String) -> Void
    let requestForget: () -> Void

    private let words = L10n.app

    var body: some View {
        VStack(alignment: .leading, spacing: DishSpace.s5) {
            SectionHeader(title: sectionTitle)
            if detail.isConnected {
                immediateFunctionsCard
                capabilitiesCard
            }
            tuningButtons
        }
    }

    private var immediateFunctionsCard: some View {
        VStack(alignment: .leading, spacing: DishSpace.s4) {
            SectionHeader(title: detail.functions.title)
            ForEach(detail.functions.switches) { row in
                switchRow(row)
            }
            if let touchpad = detail.functions.touchpad {
                touchpadRow(touchpad)
            }
            if let lightbar = detail.functions.lightbar {
                lightbarRow(lightbar)
            }
            if let nothing = detail.functions.nothing {
                Text(nothing)
                    .dishFont(.detail)
                    .foregroundColor(DishTheme.muted)
            }
        }
        .padding(DishSpace.s6)
        .background(RoundedRectangle(cornerRadius: DishSize.cardRadius, style: .continuous).fill(DishTheme.surface))
        .overlay(
            RoundedRectangle(cornerRadius: DishSize.cardRadius, style: .continuous)
                .strokeBorder(DishTheme.cardStroke, lineWidth: DishSize.hairline)
        )
    }

    private var capabilitiesCard: some View {
        VStack(alignment: .leading, spacing: DishSpace.s4) {
            SectionHeader(title: detail.capabilities.title)
            if detail.capabilities.items.isEmpty {
                Text(detail.capabilities.fallback)
                    .dishFont(.detail)
                    .foregroundColor(DishTheme.muted)
            } else {
                FlowLayout(spacing: DishSpace.s3) {
                    ForEach(detail.capabilities.items) { item in
                        HStack(spacing: DishSpace.s2) {
                            Image(systemName: item.symbol)
                                .dishFont(.caption)
                                .foregroundColor(DishTheme.muted)
                            Text(item.label)
                                .dishFont(.caption)
                                .foregroundColor(DishTheme.onSurface)
                        }
                        .padding(.horizontal, DishSpace.s4)
                        .padding(.vertical, DishSpace.s2)
                        .background(DishTheme.surfaceDim)
                        .clipShape(RoundedRectangle(cornerRadius: DishSize.chipRadius, style: .continuous))
                    }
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

    private func switchRow(_ row: FunctionSwitchState) -> some View {
        VStack(alignment: .leading, spacing: DishSpace.s2) {
            Toggle(isOn: Binding(get: { row.on }, set: { setSwitch(row.key, $0) })) {
                VStack(alignment: .leading, spacing: DishSpace.s1) {
                    Text(row.title)
                        .dishFont(.body)
                        .foregroundColor(DishTheme.onSurface)
                    Text(row.detail)
                        .dishFont(.caption)
                        .foregroundColor(DishTheme.muted)
                }
            }
            .toggleStyle(.switch)
            if let offLabel = row.offInSettingsLabel, let settingsLabel = row.goToSettingsLabel {
                settingsDisabledNotice(offLabel: offLabel, settingsLabel: settingsLabel)
            }
        }
    }

    private func touchpadRow(_ touchpad: TouchpadPickState) -> some View {
        VStack(alignment: .leading, spacing: DishSpace.s3) {
            Text(touchpad.title)
                .dishFont(.body)
                .foregroundColor(DishTheme.onSurface)
            Picker(touchpad.title, selection: Binding(get: { touchpad.selected }, set: { setTouchpad($0) })) {
                ForEach(touchpad.options) { option in
                    Text(option.label)
                        .tag(option.id)
                        .disabled(!option.enabled)
                }
            }
            .labelsHidden()
            .pickerStyle(.segmented)
            if let offLabel = touchpad.offInSettingsLabel, let settingsLabel = touchpad.goToSettingsLabel {
                settingsDisabledNotice(offLabel: offLabel, settingsLabel: settingsLabel)
            }
        }
    }

    private func lightbarRow(_ lightbar: LightbarPickState) -> some View {
        VStack(alignment: .leading, spacing: DishSpace.s3) {
            VStack(alignment: .leading, spacing: DishSpace.s1) {
                Text(lightbar.title)
                    .dishFont(.body)
                    .foregroundColor(DishTheme.onSurface)
                Text(lightbar.detail)
                    .dishFont(.caption)
                    .foregroundColor(DishTheme.muted)
            }
            Picker(lightbar.title, selection: Binding(get: { lightbar.selected }, set: { setLightbar($0) })) {
                ForEach(LightbarMode.allCases) { mode in
                    Text(lightbarModeText(mode, words: words)).tag(mode)
                }
            }
            .labelsHidden()
            .pickerStyle(.segmented)
            if let offLabel = lightbar.offInSettingsLabel, let settingsLabel = lightbar.goToSettingsLabel {
                settingsDisabledNotice(offLabel: offLabel, settingsLabel: settingsLabel)
            }
        }
    }

    private func settingsDisabledNotice(offLabel: String, settingsLabel: String) -> some View {
        HStack(spacing: DishSpace.s4) {
            StateChip(text: offLabel, color: DishTheme.warning)
            Button(settingsLabel, action: goToSettings)
                .buttonStyle(.link)
                .dishFont(.caption)
        }
    }

    private var tuningButtons: some View {
        FlowLayout(spacing: DishSpace.s4) {
            if detail.isConnected {
                Button(detail.deadZonesLabel, action: openDeadZones)
                    .buttonStyle(.bordered)
                    .buttonBorderShape(.roundedRectangle(radius: DishSize.tileRadius))
                Button(detail.inspectorLabel, action: openInspector)
                    .buttonStyle(.bordered)
                    .buttonBorderShape(.roundedRectangle(radius: DishSize.tileRadius))
            }
            if let check = detail.checkButtonsLabel {
                Button(check, action: openCheckButtons)
                    .buttonStyle(.bordered)
                    .buttonBorderShape(.roundedRectangle(radius: DishSize.tileRadius))
            }
            if let key = detail.helpSupportDeviceKey {
                Button(detail.helpSupportLabel) { openHelpSupport(key) }
                    .buttonStyle(.bordered)
                    .buttonBorderShape(.roundedRectangle(radius: DishSize.tileRadius))
            }
            if let forget = detail.forgetController {
                Button(forget.buttonLabel, role: .destructive, action: requestForget)
                    .buttonStyle(.bordered)
                    .buttonBorderShape(.roundedRectangle(radius: DishSize.tileRadius))
            }
        }
    }
}
