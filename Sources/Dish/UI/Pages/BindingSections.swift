// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishEngine
import SwiftUI

/// Shared binding section primitives (`BindingSection`, `FunctionsSection`,
/// `CarriesSection`, `BindingBar`) used by `ControllerPage` and `SetupPage`.
struct BindingSection<Content: View>: View {
    struct HeaderButton {
        let title: String
        let action: () -> Void
    }

    let title: String
    var headerButton: HeaderButton?
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: DishSpace.s4) {
            HStack(spacing: DishSpace.s4) {
                SectionHeader(title: title)
                if let headerButton {
                    Spacer()
                    Button(headerButton.title, action: headerButton.action)
                        .buttonStyle(.bordered)
                        .buttonBorderShape(.roundedRectangle(radius: DishSize.controlRadius))
                }
            }
            content
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct FunctionsSection: View {
    let state: FunctionsSectionState
    let edit: (BindingDraftEvent) -> Void

    var body: some View {
        BindingSection(title: state.title) {
            ForEach(state.switches) { row in
                Toggle(isOn: switchBinding(row)) {
                    VStack(alignment: .leading, spacing: DishSpace.s1) {
                        Text(row.title)
                            .dishFont(.detail)
                            .foregroundColor(DishTheme.onSurface)
                        Text(row.detail)
                            .dishFont(.caption)
                            .foregroundColor(DishTheme.muted)
                    }
                }
                .toggleStyle(.switch)
            }
            if let touchpad = state.touchpad {
                HStack {
                    Text(touchpad.title)
                        .dishFont(.detail)
                        .foregroundColor(DishTheme.onSurface)
                    Spacer()
                    Picker(touchpad.title, selection: touchpadBinding(touchpad)) {
                        ForEach(touchpad.options) { option in
                            Text(option.label).tag(option.id).disabled(!option.enabled)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                    .fixedSize()
                }
            }
            if let nothing = state.nothing {
                Text(nothing)
                    .dishFont(.caption)
                    .foregroundColor(DishTheme.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func switchBinding(_ row: FunctionSwitchState) -> Binding<Bool> {
        Binding(get: { row.on }, set: { on in
            if let event = switchEvent(row.key, on: on) {
                edit(event)
            }
        })
    }

    private func touchpadBinding(_ touchpad: TouchpadPickState) -> Binding<TouchpadPick> {
        Binding(get: { touchpad.selected }, set: { edit(.setTouchpad($0)) })
    }
}

struct CarriesSection: View {
    let state: CarriesSectionState

    var body: some View {
        VStack(alignment: .leading, spacing: DishSpace.s4) {
            HStack {
                SectionHeader(title: state.title)
                Spacer()
                Text(state.summary)
                    .dishFont(.monoDetail)
                    .foregroundColor(DishTheme.muted)
            }
            ForEach(state.rows) { row in
                HStack {
                    Text(row.label)
                        .dishFont(.caption)
                        .foregroundColor(DishTheme.onSurface)
                    Spacer()
                    Text(row.verdict)
                        .dishFont(.caption)
                        .foregroundColor(row.color)
                }
                .help(row.help)
            }
        }
        .padding(DishSpace.s6)
        .background(DishTheme.surface)
        .overlay(RoundedRectangle(cornerRadius: DishSize.cardRadius).stroke(DishTheme.cardStroke, lineWidth: DishSize.hairline))
        .clipShape(RoundedRectangle(cornerRadius: DishSize.cardRadius))
    }
}

/// The bar pinned under the editor: Unbind while the page opened on a
/// binding, the hint, Cancel and Apply.
struct BindingBar: View {

    struct Actions {
        let unbind: () -> Void
        let cancel: () -> Void
        let apply: () -> Void
    }

    let state: BindingBarState
    let actions: Actions

    var body: some View {
        HStack(spacing: DishSpace.s4) {
            if let unbind = state.unbind {
                Button(unbind, role: .destructive, action: actions.unbind)
                    .buttonStyle(.bordered)
                    .buttonBorderShape(.roundedRectangle(radius: DishSize.controlRadius))
            }
            Text(state.hint)
                .dishFont(.caption)
                .foregroundColor(DishTheme.muted)
                .lineLimit(1)
            Spacer()
            if let cancel = state.cancel {
                Button(cancel, action: actions.cancel)
                    .buttonStyle(.bordered)
                    .buttonBorderShape(.roundedRectangle(radius: DishSize.controlRadius))
                    .keyboardShortcut(.cancelAction)
            }
            Button(state.apply, action: actions.apply)
                .buttonStyle(.borderedProminent)
                .tint(DishTheme.primary)
                .buttonBorderShape(.roundedRectangle(radius: DishSize.controlRadius))
                .disabled(!state.applyEnabled)
                .keyboardShortcut(.defaultAction)
        }
        .frame(maxWidth: DishSize.contentMaxGrid, alignment: .leading)
        .padding(.horizontal, DishSpace.page)
        .padding(.vertical, DishSpace.s6)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
