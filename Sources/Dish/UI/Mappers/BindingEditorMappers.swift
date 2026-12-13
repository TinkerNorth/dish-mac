// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishEngine
import Foundation
import SwiftUI

/// Narrow inputs for `BindingEditorPage` (M-2, V14: never reads `ShellFacts`).
struct BindingEditorInputs {
    let slotId: String
    let slots: [ControllerSlot]
    let connections: [ConnectionSummary]
    let facts: BindingPageFacts
    let micPermitted: Bool

    init(
        slotId: String,
        slots: [ControllerSlot],
        connections: [ConnectionSummary],
        facts: BindingPageFacts,
        micPermitted: Bool = true
    ) {
        self.slotId = slotId
        self.slots = slots
        self.connections = connections
        self.facts = facts
        self.micPermitted = micPermitted
    }
}

/// Pure M-2 BindingEditor state: Destination + Emulate as ONLY, D-5 per-PC
/// memory note ("Last used on <PC>"), live 12-feature F1–F3 matrix, persistent
/// ErrorBanner on apply failure, ApplyOverlay, and N-14 leave guard.
struct BindingEditorPageState: Equatable {
    let content: BindingEditorContent
    let overlay: ApplyOverlayState?
    let errorBanner: String?
    let leave: LeaveDialogState
    let dirty: Bool
    let popsOnClose: Bool
}

enum BindingEditorContent: Equatable {
    case opening
    case missing(title: String, body: String)
    case editing(BindingEditorDraftState)
}

struct BindingEditorDraftState: Equatable {
    let draft: BindingDraft
    let controllerName: String
    let controllerDetail: String
    let destination: DestinationSectionState
    let emulate: EmulateSectionState?
    let perPcMemoryNote: String?
    let matrixTitle: String
    let matrix: [FeatureMatrixRow]
    let bar: BindingBarState
    let isStreaming: Bool
    let boundPcName: String?
}

func bindingEditorPageState(_ inputs: BindingEditorInputs, words: L10n = .app) -> BindingEditorPageState {
    let binding = inputs.facts.binding
    let slot = inputs.slots.first { $0.id == inputs.slotId }
    let draft = binding.draft.flatMap { $0.slotId == inputs.slotId ? $0 : nil }
    let content = editorContent(slot: slot, draft: draft, inputs: inputs, words: words)
    let destName = draft?.current.connectionId.flatMap { id in
        inputs.connections.first { $0.id == id }.map { connectionTitle($0) }
    } ?? ""
    let overlay = applyOverlay(binding.progress, pad: slot?.name ?? "", host: destName, words: words)
    let banner = persistentApplyBanner(binding.progress, host: destName, words: words)
    return BindingEditorPageState(
        content: content,
        overlay: overlay,
        errorBanner: banner,
        leave: LeaveDialogState(
            title: words.discardUnsavedChanges,
            message: words.bindingHasUnappliedChanges,
            discard: words.discard,
            keep: words.keepEditing
        ),
        dirty: draft.map(isBindingEditorDirty) ?? false,
        popsOnClose: binding.progress == .done
    )
}

/// M-2: BindingEditor is dirty ONLY when Destination or Emulate as changed.
func isBindingEditorDirty(_ draft: BindingDraft) -> Bool {
    draft.current.connectionId != draft.original.connectionId
        || draft.current.emulatedType != draft.original.emulatedType
}

private func editorContent(
    slot: ControllerSlot?,
    draft: BindingDraft?,
    inputs: BindingEditorInputs,
    words: L10n
) -> BindingEditorContent {
    guard let slot else {
        return .missing(title: words.controllerDisconnected, body: words.plugItBackInToConfigure)
    }
    guard let draft else {
        return .opening
    }
    let candidate = inputs.facts.binding.candidate ?? slot
    let destination = destinationSection(slot, draft: draft, connections: inputs.connections, words: words)
    let emulate = emulateSection(candidate, draft: draft, words: words)
    let memoryNote = perPcMemoryLabel(draft: draft, connections: inputs.connections, words: words)
    let matrix = featureMatrixRows(slot: candidate, global: inputs.facts.forwarding, micPermitted: inputs.micPermitted, words: words)
    let isStreaming = slot.boundStatus.map { $0.live == .connected || $0.live == .unstable } ?? false
    let boundPcName = slot.boundStatus.map { connectionTitle($0) }
    return .editing(
        BindingEditorDraftState(
            draft: draft,
            controllerName: slot.name,
            controllerDetail: padFamilyName(slot.family),
            destination: destination,
            emulate: emulate,
            perPcMemoryNote: memoryNote,
            matrixTitle: words.whatCarries,
            matrix: matrix,
            bar: bindingBar(draft, progress: inputs.facts.binding.progress, words: words),
            isStreaming: isStreaming,
            boundPcName: boundPcName
        )
    )
}

private func perPcMemoryLabel(draft: BindingDraft, connections: [ConnectionSummary], words: L10n) -> String? {
    guard let connId = draft.current.connectionId, draft.current.emulatedType != nil,
          let pc = connections.first(where: { $0.id == connId }) else { return nil }
    return words.lastUsedOn(connectionTitle(pc))
}

private func persistentApplyBanner(_ progress: ApplyProgress, host: String, words: L10n) -> String? {
    guard case let .failed(failure) = progress else { return nil }
    switch failure {
    case .rejected: return words.couldntBind
    case .hostUnreachable: return words.pcIsBusy
    case .padGone: return words.controllerDisconnected
    case .cancelled: return nil
    }
}
