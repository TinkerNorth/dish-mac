// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishEngine
import Foundation
import SwiftUI

/// Narrow inputs for unified `ControllerPage` (D-82, V14: never reads `ShellFacts`).
struct ControllerDetailInputs {
    let slotId: String
    let slots: [ControllerSlot]
    let connections: [ConnectionSummary]
    let facts: BindingPageFacts
    let moonlight: MoonlightFacts
    let micPermitted: Bool

    init(
        slotId: String,
        slots: [ControllerSlot],
        connections: [ConnectionSummary],
        facts: BindingPageFacts,
        moonlight: MoonlightFacts = MoonlightFacts(),
        micPermitted: Bool = true
    ) {
        self.slotId = slotId
        self.slots = slots
        self.connections = connections
        self.facts = facts
        self.moonlight = moonlight
        self.micPermitted = micPermitted
    }
}

struct ControllerBindingSummary: Equatable {
    let isBound: Bool
    let destinationName: String
    let emulatedAs: String
    let isStreaming: Bool
    let boundConnectionId: String?
    let configureLabel: String
    let unbindLabel: String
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

struct ControllerDetailLoadedState: Equatable {
    let id: String
    let name: String
    let detailLine: String
    let batteryText: String?
    let path: PadPathState?
    let draft: BindingDraft
    let destination: DestinationSectionState
    let emulate: EmulateSelectionState?
    let bar: BindingBarState
    let overlay: ApplyOverlayState?
    let errorBanner: String?
    let leave: LeaveDialogState
    let dirty: Bool
    let popsOnClose: Bool
    let applyFeedback: ApplyFeedbackOutcome
    let thisControllerTitle: String
    let functions: FunctionsSectionState
    let matrixTitle: String
    let matrixSummary: String
    let matrix: [FeatureMatrixRow]
    let binding: ControllerBindingSummary
    let deadZonesLabel: String
    let checkButtonsLabel: String?
    let inspectorLabel: String
    let helpSupportDeviceKey: String?
    let helpSupportLabel: String
    let commandSpec: ControllerCardCommandSpec
}

enum ControllerPageState: Equatable {
    case missing(title: String, message: String)
    case loaded(ControllerDetailLoadedState)
}

/// Resolves twin slot IDs safely across `Standard <-> Direct` transitions (D-82).
func resolveAliasChain(_ slotId: String, aliases: [String: String]) -> String {
    var current = slotId
    var seen: Set<String> = [current]
    while let next = aliases[current], seen.insert(next).inserted {
        current = next
    }
    return current
}

func isControllerBindingDirty(_ draft: BindingDraft) -> Bool {
    draft.current.connectionId != draft.initial.connectionId
        || draft.current.emulatedType != draft.initial.emulatedType
}

func controllerPageState(_ inputs: ControllerDetailInputs, words: L10n = .app) -> ControllerPageState {
    let resolvedId = inputs.facts.resolveSlotId(inputs.slotId, slots: inputs.slots)
    guard let slot = inputs.slots.first(where: { $0.id == resolvedId }) else {
        return .missing(title: words.noControllersYet, message: words.wiredOrBluetooth)
    }
    let draft = activeDraft(slot: slot, inputs: inputs)
    let candidate = inputs.facts.binding.candidate ?? slot
    let pathInfo = inputs.facts.inputPaths[slot.id]
    let matrix = featureMatrixRows(slot: candidate, global: inputs.facts.forwarding, micPermitted: inputs.micPermitted, words: words)
    let carriesCount = matrix.filter { $0.color == DishTheme.success }.count
    return .loaded(
        buildLoadedState(
            slot: slot,
            candidate: candidate,
            draft: draft,
            pathInfo: pathInfo,
            matrix: matrix,
            matrixSummary: words.carriedOf(carriesCount, matrix.count),
            inputs: inputs,
            words: words
        )
    )
}

private func buildLoadedState(
    slot: ControllerSlot,
    candidate: ControllerSlot,
    draft: BindingDraft,
    pathInfo: SlotInputPath?,
    matrix: [FeatureMatrixRow],
    matrixSummary: String,
    inputs: ControllerDetailInputs,
    words: L10n
) -> ControllerDetailLoadedState {
    let dirty = isControllerBindingDirty(draft)
    let progress = inputs.facts.binding.progress
    let destName = destinationDisplayName(draft: draft, connections: inputs.connections)
    return ControllerDetailLoadedState(
        id: slot.id,
        name: slot.name,
        detailLine: padFamilyName(slot.family),
        batteryText: slot.battery.map { batteryChipText($0, words: words) },
        path: padPathState(pathInfo, words: words),
        draft: draft,
        destination: destinationSection(slot, draft: draft, connections: inputs.connections, moonlight: inputs.moonlight, words: words),
        emulate: emulateSelectionState(slot: slot, candidate: candidate, draft: draft, inputs: inputs, words: words),
        bar: unifiedBindingBar(draft, dirty: dirty, progress: progress, words: words),
        overlay: applyOverlay(progress, pad: slot.name, host: destName, words: words),
        errorBanner: applyFailureBanner(progress, host: destName, words: words),
        leave: LeaveDialogState(
            title: words.discardUnsavedChanges,
            message: words.bindingHasUnappliedChanges,
            discard: words.discard,
            keep: words.keepEditing
        ),
        dirty: dirty,
        popsOnClose: progress == .done,
        applyFeedback: applyFeedbackOutcome(progress),
        thisControllerTitle: words.thisController,
        functions: functionsSection(candidate, global: inputs.facts.forwarding, words: words),
        matrixTitle: words.whatCarries,
        matrixSummary: matrixSummary,
        matrix: matrix,
        binding: controllerBindingSummary(slot, words: words),
        deadZonesLabel: words.deadZonesAndMotion,
        checkButtonsLabel: slot.family == .other ? words.checkTheButtons : nil,
        inspectorLabel: words.inspectorTitle,
        helpSupportDeviceKey: helpDeviceKey(slot: slot, pathInfo: pathInfo, inputs: inputs),
        helpSupportLabel: words.helpSupportThisController,
        commandSpec: homeCommandSpec(slot: slot, inputs: inputs, words: words)
    )
}

private func activeDraft(slot: ControllerSlot, inputs: ControllerDetailInputs) -> BindingDraft {
    if let existing = inputs.facts.binding.draft,
       inputs.facts.resolveSlotId(existing.slotId, slots: inputs.slots) == slot.id
    {
        return existing.replacingSlotId(slot.id)
    }
    let choice = BindingChoice(
        connectionId: slot.boundConnectionId,
        emulatedType: slot.emulation.flatMap(emulateSelection),
        motion: slot.preferences.motion,
        rumble: slot.preferences.rumble,
        touchpad: slot.preferences.touchpad,
        mic: slot.preferences.mic,
        speaker: slot.preferences.speaker
    )
    return BindingDraft(slotId: slot.id, original: choice)
}

private func helpDeviceKey(slot: ControllerSlot, pathInfo: SlotInputPath?, inputs: ControllerDetailInputs) -> String? {
    guard pathInfo?.capturable == true else { return nil }
    return supportTarget(forSlot: slot.id, slots: inputs.slots, paths: inputs.facts.inputPaths).deviceKey
}

private func homeCommandSpec(slot: ControllerSlot, inputs: ControllerDetailInputs, words: L10n) -> ControllerCardCommandSpec {
    let surface = ControllerSurfaceFacts(
        forwarding: inputs.facts.forwarding,
        inputPaths: inputs.facts.inputPaths,
        directOffers: inputs.facts.directOffers,
        controllerRegistering: inputs.facts.controllerRegistering
    )
    let home = HomeInputs(slots: inputs.slots, connections: inputs.connections, surface: surface, micPermitted: inputs.micPermitted)
    return homeControllerCard(slot, inputs: home, words: words).commandSpec
}

private func destinationDisplayName(draft: BindingDraft, connections: [ConnectionSummary]) -> String {
    guard let id = draft.current.connectionId else { return "" }
    return connections.first { $0.id == id }.map(connectionTitle) ?? id
}

private func applyFailureBanner(_ progress: ApplyProgress, host: String, words: L10n) -> String? {
    guard case let .failed(failure) = progress else { return nil }
    switch failure {
    case .hostUnreachable, .rejected, .padGone:
        return failureLine(failure, pad: "", host: host, words: words)
    case .cancelled:
        return nil
    }
}

private func unifiedBindingBar(
    _ draft: BindingDraft,
    dirty: Bool,
    progress: ApplyProgress,
    words: L10n
) -> BindingBarState {
    let openedBound = draft.original.connectionId != nil
    let hint = draft.current.connectionId == nil ? words.pickADestination : words.nothingIsSentUntilYouApply
    return BindingBarState(
        unbind: openedBound ? words.unbind : nil,
        hint: hint,
        cancel: dirty ? words.discard : nil,
        apply: openedBound ? words.apply : words.bind,
        applyEnabled: canApply(draft) && !applyInFlight(progress)
    )
}

private func emulateSelectionState(
    slot: ControllerSlot,
    candidate: ControllerSlot,
    draft: BindingDraft,
    inputs: ControllerDetailInputs,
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

private func controllerBindingSummary(_ slot: ControllerSlot, words: L10n) -> ControllerBindingSummary {
    let isBound = slot.boundConnectionId != nil
    let boundPc = slot.boundStatus.map { connectionTitle($0) }
    let isStreaming = slot.boundStatus.map { $0.live == .connected || $0.live == .unstable } ?? false
    return ControllerBindingSummary(
        isBound: isBound,
        destinationName: boundPc ?? words.notBound,
        emulatedAs: isBound ? emulatedTypeName(slot.emulation, words: words) : words.notSet,
        isStreaming: isStreaming,
        boundConnectionId: slot.boundConnectionId,
        configureLabel: isBound ? words.configureBinding : words.bindMenu,
        unbindLabel: words.unbind
    )
}
