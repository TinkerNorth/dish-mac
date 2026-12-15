// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishEngine
import SwiftUI

/// Selectable `Emulate as` card list with active outline/fill, checkmark, and
/// D-005 `"Last used on <PC>"` badge (D-82).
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

/// Live 12-feature F1–F3 `What carries` capability matrix card.
struct ControllerMatrixCard: View {
    let title: String
    let summary: String
    let rows: [FeatureMatrixRow]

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
                HStack {
                    Text(row.label)
                        .dishFont(.detail)
                        .foregroundColor(DishTheme.onSurface)
                    Spacer(minLength: DishSpace.s4)
                    Text(row.verdict)
                        .dishFont(.caption)
                        .foregroundColor(row.color)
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

/// Immediate M-2 per-controller Functions (`Off in Settings` aware) and Tuning
/// links, clearly separated below the controller's Binding flow (`THIS CONTROLLER`).
struct ThisControllerSection: View {
    let sectionTitle: String
    let detail: ControllerDetailLoadedState
    let setSwitch: (SlotSwitch, Bool) -> Void
    let setTouchpad: (TouchpadPick) -> Void
    let goToSettings: () -> Void
    let openDeadZones: () -> Void
    let openInspector: () -> Void
    let openCheckButtons: () -> Void
    let openHelpSupport: (String) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: DishSpace.s5) {
            SectionHeader(title: sectionTitle)
            immediateFunctionsCard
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
                    Text(option.label).tag(option.id)
                }
            }
            .labelsHidden()
            .pickerStyle(.segmented)
            if let offLabel = touchpad.offInSettingsLabel, let settingsLabel = touchpad.goToSettingsLabel {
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
            Button(detail.deadZonesLabel, action: openDeadZones)
                .buttonStyle(.bordered)
                .buttonBorderShape(.roundedRectangle(radius: DishSize.tileRadius))
            Button(detail.inspectorLabel, action: openInspector)
                .buttonStyle(.bordered)
                .buttonBorderShape(.roundedRectangle(radius: DishSize.tileRadius))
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
        }
    }
}
