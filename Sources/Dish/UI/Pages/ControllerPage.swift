// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishEngine
import SwiftUI

/// Immediate M-2 controller detail page (D-70): connection/battery/input path,
/// family-accurate Steam 2015 (4-pick) / 2026 (3-pick) / PS touchpad picker,
/// immediate per-controller switches (zero Save button, zero leave guard),
/// 12-feature F1–F3 matrix, tuning/diagnostics links, and binding summary with
/// Configure binding & split live-confirm / idle-Undo-toast Unbind (D-71).
struct ControllerPage: View {

    @Environment(AppModel.self) var model
    @Environment(NavigationStore.self) var navigation
    @Environment(DishNotificationCenter.self) var notifications

    let slotId: String

    @State private var pendingUnbind: UnbindConfirmation?
    private let words = L10n.app

    private var state: ControllerPageState {
        controllerPageState(
            ControllerDetailInputs(
                slotId: slotId,
                slots: model.slots,
                connections: model.connections,
                facts: model.bindingPageFacts,
                micPermitted: model.micPermitted
            ),
            words: words
        )
    }

    private var unbindPresented: Binding<Bool> {
        Binding(get: { pendingUnbind != nil }, set: {
            if !$0 {
                pendingUnbind = nil
            }
        })
    }

    var body: some View {
        switch state {
        case let .missing(title, message):
            EmptyStateCard(title: title, message: message)
                .padding(DishSpace.page)
                .frame(maxHeight: .infinity, alignment: .top)
        case let .loaded(detail):
            loadedBody(detail)
        }
    }

    private func loadedBody(_ detail: ControllerDetailLoadedState) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: DishSpace.sectionGap) {
                headerCard(detail)
                bindingCard(detail)
                immediateControlsCard(detail)
                if let path = detail.path {
                    pathCard(path, slotId: detail.id, deviceKey: detail.helpSupportDeviceKey)
                }
                matrixCard(detail)
                toolsCard(detail)
            }
            .padding(DishSpace.page)
            .frame(maxWidth: DishSize.helpColumn, alignment: .leading)
        }
        .focusedSceneValue(\.focusedCardTarget, sceneTarget(for: detail))
        .confirmationDialog(unbindDialogTitle(pendingUnbind), isPresented: unbindPresented, titleVisibility: .visible) {
            if let unbind = pendingUnbind {
                Button(unbind.confirm, role: .destructive) {
                    pendingUnbind = nil
                    model.unbind(slotId: unbind.slotId)
                }
                Button(unbind.cancel, role: .cancel) { pendingUnbind = nil }
            }
        } message: {
            if let unbind = pendingUnbind {
                Text(unbind.message)
            }
        }
    }

    private func headerCard(_ detail: ControllerDetailLoadedState) -> some View {
        HStack(spacing: DishSpace.s5) {
            Image(systemName: "gamecontroller.fill")
                .font(DishFont.tileGlyph)
                .foregroundColor(DishTheme.brandGlyph)
            VStack(alignment: .leading, spacing: DishSpace.s1) {
                Text(detail.name)
                    .dishFont(.title3)
                    .foregroundColor(DishTheme.onSurface)
                Text(detail.detailLine)
                    .dishFont(.caption)
                    .foregroundColor(DishTheme.muted)
            }
            Spacer(minLength: 0)
            if let battery = detail.batteryText {
                Text(battery)
                    .font(DishFont.monoDetail.dishTabular)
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

    private func bindingCard(_ detail: ControllerDetailLoadedState) -> some View {
        VStack(alignment: .leading, spacing: DishSpace.s4) {
            SectionHeader(title: words.binding)
            HStack {
                VStack(alignment: .leading, spacing: DishSpace.s1) {
                    Text(detail.binding.destinationName)
                        .dishFont(.heading)
                        .foregroundColor(DishTheme.onSurface)
                    Text(detail.binding.emulatedAs)
                        .dishFont(.caption)
                        .foregroundColor(DishTheme.muted)
                }
                Spacer(minLength: DishSpace.s4)
                Button(detail.binding.configureLabel) {
                    navigation.send(.push(.bindingEditor(slotId: detail.id)))
                }
                .buttonStyle(.borderedProminent)
                .tint(DishTheme.primary)
                .buttonBorderShape(.roundedRectangle(radius: DishSize.tileRadius))
                if detail.binding.isBound {
                    Button(detail.binding.unbindLabel, role: .destructive) {
                        requestUnbind(detail)
                    }
                    .buttonStyle(.bordered)
                    .buttonBorderShape(.roundedRectangle(radius: DishSize.tileRadius))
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

    private func immediateControlsCard(_ detail: ControllerDetailLoadedState) -> some View {
        VStack(alignment: .leading, spacing: DishSpace.s4) {
            SectionHeader(title: detail.functions.title)
            ForEach(detail.functions.switches) { row in
                Toggle(isOn: Binding(get: { row.on }, set: { model.setSlotSwitch(row.key, on: $0, slotId: detail.id) })) {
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
            }
            if let touchpad = detail.functions.touchpad {
                VStack(alignment: .leading, spacing: DishSpace.s3) {
                    Text(touchpad.title)
                        .dishFont(.body)
                        .foregroundColor(DishTheme.onSurface)
                    Picker(
                        touchpad.title,
                        selection: Binding(get: { touchpad.selected }, set: { model.setTouchpadPick($0, slotId: detail.id) })
                    ) {
                        ForEach(touchpad.options) { option in
                            Text(option.label).tag(option.id)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                }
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

    private func pathCard(_ path: PadPathState, slotId: String, deviceKey: String?) -> some View {
        PadPathSection(
            state: path,
            actions: PadPathSection.Actions(
                check: { model.startInputCheck(slotId: slotId) },
                pick: { _ = model.pickInputPath(slotId: slotId, $0) },
                helpSupport: {
                    if let deviceKey {
                        navigation.send(.push(.helpSupport(deviceKey: deviceKey)))
                    }
                }
            )
        )
        .padding(DishSpace.s6)
        .background(RoundedRectangle(cornerRadius: DishSize.cardRadius, style: .continuous).fill(DishTheme.surface))
        .overlay(
            RoundedRectangle(cornerRadius: DishSize.cardRadius, style: .continuous)
                .strokeBorder(DishTheme.cardStroke, lineWidth: DishSize.hairline)
        )
    }

    private func matrixCard(_ detail: ControllerDetailLoadedState) -> some View {
        VStack(alignment: .leading, spacing: DishSpace.s3) {
            SectionHeader(title: detail.matrixTitle)
            ForEach(detail.matrix) { row in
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

    private func toolsCard(_ detail: ControllerDetailLoadedState) -> some View {
        HStack(spacing: DishSpace.s4) {
            Button(detail.deadZonesLabel) {
                navigation.send(.push(.deadZones(slotId: detail.id)))
            }
            .buttonStyle(.bordered)
            .buttonBorderShape(.roundedRectangle(radius: DishSize.tileRadius))
            Button(detail.inspectorLabel) {
                navigation.send(.push(.inspector(slotId: detail.id)))
            }
            .buttonStyle(.bordered)
            .buttonBorderShape(.roundedRectangle(radius: DishSize.tileRadius))
            if let check = detail.checkButtonsLabel {
                Button(check) {
                    navigation.send(.push(.checkButtons(slotId: detail.id)))
                }
                .buttonStyle(.bordered)
                .buttonBorderShape(.roundedRectangle(radius: DishSize.tileRadius))
            }
            if let key = detail.helpSupportDeviceKey {
                Button(detail.helpSupportLabel) {
                    navigation.send(.push(.helpSupport(deviceKey: key)))
                }
                .buttonStyle(.bordered)
                .buttonBorderShape(.roundedRectangle(radius: DishSize.tileRadius))
            }
        }
    }

    private func requestUnbind(_ detail: ControllerDetailLoadedState) {
        if detail.binding.isStreaming {
            pendingUnbind = unbindConfirmation(
                slotId: detail.id,
                controllerName: detail.name,
                pcName: detail.binding.destinationName,
                words: words
            )
            return
        }
        let previousConnection = detail.binding.boundConnectionId
        model.unbind(slotId: detail.id)
        if let previousConnection {
            let undo = DishNotification.Action(label: words.undo) {
                model.bind(slotId: detail.id, connectionId: previousConnection)
            }
            notifications.info(title: words.unboundToast(detail.name), action: undo, key: "unbind.\(detail.id)")
        }
    }

    private func sceneTarget(for detail: ControllerDetailLoadedState) -> FocusedCardTarget {
        let groups = controllerCardCommandGroups(detail.commandSpec, words: words)
        return FocusedCardTarget(id: detail.id, kind: .controller, groups: groups, canOpen: false) { command in
            switch command {
            case .allow: model.setSlotSwitch(.mic, on: true, slotId: detail.id)
            case .useDirect: _ = model.pickInputPath(slotId: detail.id, .direct)
            case .checkButtons: navigation.send(.push(.checkButtons(slotId: detail.id)))
            case .bind, .bindElsewhere, .tryAgain, .configureBinding:
                navigation.send(.push(.bindingEditor(slotId: detail.id)))
            case .unbind: requestUnbind(detail)
            default: break
            }
        }
    }
}
