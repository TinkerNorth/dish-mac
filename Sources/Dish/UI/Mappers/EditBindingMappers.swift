// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishEngine
import Foundation
import SwiftUI

/// Narrow inputs for dedicated `EditBindingPage` (D-88, strictly Draft + Apply).
struct EditBindingInputs {
    let slotId: String
    let preselectedConnectionId: String?
    let slots: [ControllerSlot]
    let offlineSlots: [ControllerSlot]
    let connections: [ConnectionSummary]
    let facts: BindingPageFacts
    let moonlight: MoonlightFacts
    let micPermitted: Bool

    init(
        slotId: String,
        preselectedConnectionId: String? = nil,
        slots: [ControllerSlot],
        offlineSlots: [ControllerSlot] = [],
        connections: [ConnectionSummary],
        facts: BindingPageFacts,
        moonlight: MoonlightFacts = MoonlightFacts(),
        micPermitted: Bool = true
    ) {
        self.slotId = slotId
        self.preselectedConnectionId = preselectedConnectionId
        self.slots = slots
        self.offlineSlots = offlineSlots
        self.connections = connections
        self.facts = facts
        self.moonlight = moonlight
        self.micPermitted = micPermitted
    }
}

struct EmulateOptionRow: Equatable, Identifiable {
    let id: Int?
    let label: String
    let badge: String?
    let selected: Bool
    let borderColor: Color
    let borderWidth: CGFloat
    let fillColor: Color
    let checkmarkGlyph: String
    let checkmarkColor: Color
}

struct EmulateSelectionState: Equatable {
    let title: String
    let options: [EmulateOptionRow]
    let detail: String
}

struct EditBindingLoadedState: Equatable {
    let id: String
    let name: String
    let detailLine: String
    let batteryText: String?
    let isConnected: Bool
    let controllerSettingsLabel: String
    let draft: BindingDraft
    let destination: DestinationSectionState
    let emulate: EmulateSelectionState?
    let matrixTitle: String
    let matrixSummary: String
    let matrix: [FeatureMatrixRow]
    let bar: BindingBarState
    let overlay: ApplyOverlayState?
    let errorBanner: String?
    let leave: LeaveDialogState
    let dirty: Bool
    let popsOnClose: Bool
    let applyFeedback: ApplyFeedbackOutcome
    let isStreaming: Bool
    let destinationName: String
    let commandSpec: BindingCardCommandSpec
    let features: BindingFeatures?
}

enum EditBindingPageState: Equatable {
    case missing(title: String, message: String)
    case loaded(EditBindingLoadedState)
}

func isControllerBindingDirty(_ draft: BindingDraft) -> Bool {
    draft.current.connectionId != draft.initial.connectionId
        || draft.current.emulatedType != draft.initial.emulatedType
}

/// Returns the initial preselected connection ID only before `EditBindingPage` consumes it.
func activePreselectedConnectionId(_ raw: String?, consumed: Bool) -> String? {
    consumed ? nil : raw
}

/// True when the navigation stack still holds this `EditBindingPage` (for example
/// while `Controller settings ›` is pushed on top of it, or across a twin-slot swap).
func isEditBindingStillOnStack(path: [Page], slotId: String, aliases: [String: String]) -> Bool {
    let target = resolveAliasChain(slotId, aliases: aliases)
    return path.contains { page in
        guard case let .editBinding(stackSlotId, _) = page else { return false }
        return resolveAliasChain(stackSlotId, aliases: aliases) == target
    }
}

/// Returns the first non-nil destination ID from an `EditBindingLoadedState` draft
/// for menu-bar `Pair` / `Reconnect` actions.
func editBindingTargetConnectionId(_ detail: EditBindingLoadedState) -> String? {
    detail.draft.current.connectionId ?? detail.draft.original.connectionId
}

func editBindingPageState(_ inputs: EditBindingInputs, words: L10n = .app) -> EditBindingPageState {
    let allSlots = inputs.slots + inputs.offlineSlots
    let resolvedId = inputs.facts.resolveSlotId(inputs.slotId, slots: allSlots)
    guard let slot = allSlots.first(where: { $0.id == resolvedId }) else {
        return .missing(title: words.noControllersYet, message: words.wiredOrBluetooth)
    }
    let draft = activeBindingDraft(slot: slot, inputs: inputs, allSlots: allSlots)
    let candidate = inputs.facts.binding.candidate ?? slot
    let path = inputs.facts.inputPaths[slot.id]
    let offersDirect = path?.source == .standard
        && (path?.picks.contains(.direct) == true || inputs.facts.directOffers.contains { $0.name == slot.name })
    let matrix = featureMatrixRows(
        slot: candidate,
        global: inputs.facts.forwarding,
        micPermitted: inputs.micPermitted,
        offersDirect: offersDirect,
        words: words
    )
    let carriesCount = matrix.count { $0.color == DishTheme.success }
    return .loaded(
        buildEditBindingLoadedState(
            slot: slot,
            candidate: candidate,
            draft: draft,
            path: path,
            matrix: matrix,
            matrixSummary: words.carriedOf(carriesCount, matrix.count),
            inputs: inputs,
            words: words
        )
    )
}

private func buildEditBindingLoadedState(
    slot: ControllerSlot,
    candidate: ControllerSlot,
    draft: BindingDraft,
    path: SlotInputPath?,
    matrix: [FeatureMatrixRow],
    matrixSummary: String,
    inputs: EditBindingInputs,
    words: L10n
) -> EditBindingLoadedState {
    let dirty = isControllerBindingDirty(draft)
    let progress = inputs.facts.binding.progress
    let destName = bindingDestinationName(draft: draft, connections: inputs.connections)
    let isStreaming = slot.boundStatus.map { $0.live == .connected || $0.live == .unstable } ?? false
    let card = currentBindingCard(slot: slot, inputs: inputs, words: words)
    return EditBindingLoadedState(
        id: slot.id,
        name: slot.name,
        detailLine: controllerConnectionDetail(slot, path: path, words: words),
        batteryText: slot.isConnected ? slot.battery.map { batteryChipText($0, words: words) } : nil,
        isConnected: slot.isConnected,
        controllerSettingsLabel: words.controllerSettings,
        draft: draft,
        destination: destinationSection(slot, draft: draft, connections: inputs.connections, moonlight: inputs.moonlight, words: words),
        emulate: emulateSelectionState(slot: slot, candidate: candidate, draft: draft, inputs: inputs, words: words),
        matrixTitle: words.whatReachesYourGame,
        matrixSummary: matrixSummary,
        matrix: matrix,
        bar: editBindingBar(draft, dirty: dirty, isConnected: slot.isConnected, progress: progress, words: words),
        overlay: applyOverlay(progress, pad: slot.name, host: destName, words: words),
        errorBanner: editBindingFailureBanner(progress, host: destName, words: words),
        leave: LeaveDialogState(
            title: words.discardUnsavedChanges,
            message: words.bindingHasUnappliedChanges,
            discard: words.discard,
            keep: words.keepEditing
        ),
        dirty: dirty,
        popsOnClose: progress == .done,
        applyFeedback: applyFeedbackOutcome(progress),
        isStreaming: isStreaming,
        destinationName: destName,
        commandSpec: card.commandSpec,
        features: card.isStreaming ? card.visual.features : nil
    )
}

private func currentBindingCard(
    slot: ControllerSlot,
    inputs: EditBindingInputs,
    words: L10n
) -> HomeBindingCardModel {
    let surface = ControllerSurfaceFacts(
        forwarding: inputs.facts.forwarding,
        inputPaths: inputs.facts.inputPaths,
        directOffers: inputs.facts.directOffers,
        controllerRegistering: inputs.facts.controllerRegistering
    )
    let home = HomeInputs(
        slots: inputs.slots,
        offlineSlots: inputs.offlineSlots,
        connections: inputs.connections,
        surface: surface,
        micPermitted: inputs.micPermitted
    )
    return homeBindingCard(slot, inputs: home, words: words)
}

private func activeBindingDraft(
    slot: ControllerSlot,
    inputs: EditBindingInputs,
    allSlots: [ControllerSlot]
) -> BindingDraft {
    if let existing = inputs.facts.binding.draft,
       inputs.facts.resolveSlotId(existing.slotId, slots: allSlots) == slot.id
    {
        return existing.replacingSlotId(slot.id)
    }
    let original = BindingChoice(
        connectionId: slot.boundConnectionId,
        emulatedType: slot.emulation.flatMap(emulateSelection),
        motion: slot.preferences.motion,
        rumble: slot.preferences.rumble,
        touchpad: slot.preferences.touchpad,
        mic: slot.preferences.mic,
        speaker: slot.preferences.speaker
    )
    var initial = original
    if let preselected = inputs.preselectedConnectionId {
        initial.connectionId = preselected
    }
    return BindingDraft(slotId: slot.id, original: original, initial: initial)
}

private func bindingDestinationName(draft: BindingDraft, connections: [ConnectionSummary]) -> String {
    guard let id = draft.current.connectionId else { return "" }
    return connections.first { $0.id == id }.map(connectionTitle) ?? id
}

private func editBindingFailureBanner(_ progress: ApplyProgress, host: String, words: L10n) -> String? {
    guard case let .failed(failure) = progress else { return nil }
    switch failure {
    case .hostUnreachable, .rejected, .padGone:
        return failureLine(failure, pad: "", host: host, words: words)
    case .cancelled:
        return nil
    }
}

private func editBindingBar(
    _ draft: BindingDraft,
    dirty: Bool,
    isConnected: Bool,
    progress: ApplyProgress,
    words: L10n
) -> BindingBarState {
    let openedBound = draft.original.connectionId != nil
    let hint = if !isConnected {
        words.plugItBackInToConfigure
    } else if draft.current.connectionId == nil {
        words.pickADestination
    } else {
        words.nothingIsSentUntilYouApply
    }
    return BindingBarState(
        unbind: openedBound ? words.unbind : nil,
        hint: hint,
        cancel: dirty ? words.discard : nil,
        apply: openedBound ? words.apply : words.bind,
        applyEnabled: isConnected && canApply(draft) && !applyInFlight(progress)
    )
}

private func emulateSelectionState(
    slot: ControllerSlot,
    candidate: ControllerSlot,
    draft: BindingDraft,
    inputs: EditBindingInputs,
    words: L10n
) -> EmulateSelectionState? {
    guard let connectionId = draft.current.connectionId, let emulation = candidate.emulation else { return nil }
    let picker = emulatePicker(for: candidate, emulation, words: words)
    let rememberedType = rememberedTypeForConnection(
        connectionId: connectionId,
        slot: slot,
        emulation: emulation,
        lastUsed: inputs.facts.lastUsedEmulateTypes
    )
    let pcName = inputs.connections.first { $0.id == connectionId }.map(connectionTitle)
    let rows = picker.options.map { option -> EmulateOptionRow in
        let isSelected = option.id == draft.current.emulatedType
        let showLastUsed = rememberedType != nil && option.id == rememberedType
        return EmulateOptionRow(
            id: option.id,
            label: option.label,
            badge: showLastUsed ? pcName.map { words.lastUsedOn($0) } : nil,
            selected: isSelected,
            borderColor: isSelected ? DishTheme.primary : DishTheme.outlineStrong,
            borderWidth: isSelected ? DishSize.selectedStroke : DishSize.hairline,
            fillColor: isSelected ? DishTheme.chipFill : DishTheme.surface,
            checkmarkGlyph: isSelected ? "checkmark.circle.fill" : "circle",
            checkmarkColor: isSelected ? DishTheme.primary : DishTheme.muted
        )
    }
    return EmulateSelectionState(title: words.emulateAs, options: rows, detail: picker.detail)
}

private func rememberedTypeForConnection(
    connectionId: String,
    slot: ControllerSlot,
    emulation: SlotEmulation,
    lastUsed: [SlotKey: Int]
) -> Int? {
    if let cached = lastUsed[SlotKey(connectionId: connectionId, slotId: slot.id)] {
        return cached
    }
    if slot.boundConnectionId == connectionId, emulation.isOverride {
        return emulation.type
    }
    return nil
}
