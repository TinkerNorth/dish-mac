// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishEngine
import SwiftUI

/// Drafted M-2 Binding Editor (D-70, D-71, D-5): edits ONLY Destination and
/// Emulate as with N-14 leave guard, D-5 "Last used on <PC>" memory, live
/// 12-feature F1–F3 matrix, persistent ErrorBanner on failure, and ApplyOverlay.
struct BindingEditorPage: View {

    @Environment(AppModel.self) var model
    @Environment(NavigationStore.self) var navigation
    @Environment(DishNotificationCenter.self) var notifications

    let slotId: String

    @State private var pendingUnbind: UnbindConfirmation?
    private let words = L10n.app

    private var state: BindingEditorPageState {
        bindingEditorPageState(
            BindingEditorInputs(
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
        let state = state
        content(state.content, banner: state.errorBanner)
            .overlay {
                if let overlay = state.overlay {
                    ApplyOverlay(state: overlay, cancel: model.cancelApply, close: closeOverlay)
                }
            }
            .confirmationDialog(state.leave.title, isPresented: leaveAsked, titleVisibility: .visible) {
                Button(state.leave.discard, role: .destructive, action: leave)
                Button(state.leave.keep, role: .cancel, action: stay)
            } message: {
                Text(state.leave.message)
            }
            .confirmationDialog(unbindDialogTitle(pendingUnbind), isPresented: unbindPresented, titleVisibility: .visible) {
                if let unbind = pendingUnbind {
                    Button(unbind.confirm, role: .destructive) {
                        pendingUnbind = nil
                        model.unbindFromDraft()
                    }
                    Button(unbind.cancel, role: .cancel) { pendingUnbind = nil }
                }
            } message: {
                if let unbind = pendingUnbind {
                    Text(unbind.message)
                }
            }
            .onChange(of: state.dirty) { _, dirty in armGuard(dirty) }
            .onAppear { model.pageAppeared(.configureBinding(slotId: slotId)) }
            .onDisappear { model.pageDisappeared(.configureBinding(slotId: slotId)) }
    }

    @ViewBuilder
    private func content(_ content: BindingEditorContent, banner: String?) -> some View {
        switch content {
        case .opening:
            Color.clear
        case let .missing(title, body):
            EmptyStateCard(title: title, message: body)
                .dishReadingColumn()
                .frame(maxHeight: .infinity, alignment: .top)
        case let .editing(editor):
            VStack(spacing: 0) {
                if let banner {
                    ErrorBanner(message: banner, onDismiss: model.dismissApply)
                        .frame(maxWidth: DishSize.contentMaxGrid, alignment: .leading)
                        .padding(.horizontal, DishSpace.page)
                        .padding(.top, DishSpace.s4)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                ScrollView {
                    editorColumns(editor)
                        .padding(.vertical, DishSpace.page)
                }
                Divider()
                BindingBar(state: editor.bar, actions: barActions(editor))
            }
        }
    }

    private func editorColumns(_ editor: BindingEditorDraftState) -> some View {
        TwoColumnLayout(
            breakpoint: DishSize.bindingTwoColumnBreakpoint,
            leading: 1,
            spacing: DishSpace.s8,
            singleColumnMaxWidth: DishSize.contentMaxReading,
            maxGridWidth: DishSize.contentMaxGrid,
            horizontalPadding: DishSpace.page
        ) {
            VStack(alignment: .leading, spacing: DishSpace.s8) {
                DestinationSection(
                    state: editor.destination,
                    pick: { model.editBinding(.chooseDestination($0)) },
                    manage: { navigation.send(.select(.connections)) }
                )
                if let emulate = editor.emulate {
                    emulateSection(emulate, memoryNote: editor.perPcMemoryNote)
                }
            }
            matrixColumn(title: editor.matrixTitle, rows: editor.matrix)
        }
    }

    private func emulateSection(_ emulate: EmulateSectionState, memoryNote: String?) -> some View {
        BindingSection(title: emulate.title) {
            Picker(
                emulate.title,
                selection: Binding(get: { emulate.selected }, set: { model.editBinding(.chooseType($0)) })
            ) {
                ForEach(emulate.options) { option in
                    Text(option.label).tag(option.id)
                }
            }
            .labelsHidden()
            .pickerStyle(.menu)
            if let memoryNote {
                Text(memoryNote)
                    .dishFont(.caption)
                    .foregroundColor(DishTheme.primary)
            }
            Text(emulate.detail)
                .dishFont(.caption)
                .foregroundColor(DishTheme.muted)
        }
    }

    private func matrixColumn(title: String, rows: [FeatureMatrixRow]) -> some View {
        BindingSection(title: title) {
            VStack(alignment: .leading, spacing: DishSpace.s3) {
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

    private func barActions(_ editor: BindingEditorDraftState) -> BindingBar.Actions {
        BindingBar.Actions(
            unbind: { requestUnbind(editor) },
            cancel: { navigation.send(.pop) },
            apply: { model.applyBinding(editor.draft) }
        )
    }

    private func requestUnbind(_ editor: BindingEditorDraftState) {
        if editor.isStreaming {
            pendingUnbind = unbindConfirmation(
                slotId: slotId,
                controllerName: editor.controllerName,
                pcName: editor.boundPcName,
                words: words
            )
            return
        }
        let previousConnection = editor.draft.original.connectionId
        model.unbindFromDraft()
        if let previousConnection {
            let undo = DishNotification.Action(label: words.undo) {
                model.bind(slotId: slotId, connectionId: previousConnection)
            }
            notifications.info(title: words.unboundToast(editor.controllerName), action: undo, key: "unbind.\(slotId)")
        }
    }

    private var leaveAsked: Binding<Bool> {
        Binding(get: { navigation.state.pendingLeaveGuard != nil }, set: dismissedQuestion)
    }

    private func dismissedQuestion(_ shown: Bool) {
        if !shown, navigation.state.pendingLeaveGuard != nil {
            stay()
        }
    }

    private func armGuard(_ dirty: Bool) {
        navigation.send(.guardLeave(dirty))
    }

    private func leave() {
        navigation.send(.leaveGuard(.leave))
    }

    private func stay() {
        navigation.send(.leaveGuard(.stay))
    }

    private func closeOverlay() {
        let landed = state.popsOnClose
        model.dismissApply()
        if landed {
            navigation.send(.pop)
        }
    }
}
