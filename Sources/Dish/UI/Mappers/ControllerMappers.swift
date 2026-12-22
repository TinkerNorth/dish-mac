// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishEngine
import Foundation
import SwiftUI

/// Narrow inputs for 100% immediate-apply `ControllerPage` (D-88, V14: never reads `ShellFacts`).
struct ControllerDetailInputs {
    let slotId: String
    let slots: [ControllerSlot]
    let offlineSlots: [ControllerSlot]
    let connections: [ConnectionSummary]
    let facts: BindingPageFacts
    let micPermitted: Bool

    init(
        slotId: String,
        slots: [ControllerSlot],
        offlineSlots: [ControllerSlot] = [],
        connections: [ConnectionSummary],
        facts: BindingPageFacts,
        micPermitted: Bool = true
    ) {
        self.slotId = slotId
        self.slots = slots
        self.offlineSlots = offlineSlots
        self.connections = connections
        self.facts = facts
        self.micPermitted = micPermitted
    }
}

/// Top binding hand-off card on `ControllerPage` linking cleanly into `EditBindingPage`.
struct ControllerBindingSummary: Equatable {
    let sectionTitle: String
    let isBound: Bool
    let statusText: String
    let statusTone: Color
    let hasLiveDot: Bool
    let destinationName: String
    let emulatedAs: String?
    let isStreaming: Bool
    let boundConnectionId: String?
    let actionLabel: String
    let actionProminent: Bool
    let canAct: Bool
    let unbindLabel: String
}

/// Confirmation text for forgetting an offline remembered controller (`C15`, D-88).
struct ForgetControllerConfirmation: Equatable {
    let slotId: String
    let buttonLabel: String
    let title: String
    let message: String
    let confirm: String
    let cancel: String
}

func forgetControllerDialogTitle(_ forget: ForgetControllerConfirmation?) -> String {
    forget?.title ?? ""
}

struct ControllerCapabilitiesSummaryState: Equatable {
    let title: String
    let items: [ControllerTileVisual.SupportGlyph]
    let fallback: String
}

struct ControllerDetailLoadedState: Equatable {
    let id: String
    let name: String
    let detailLine: String
    let batteryText: String?
    let isConnected: Bool
    let binding: ControllerBindingSummary
    let path: PadPathState?
    let directOffers: [DirectOfferCardState]
    let thisControllerTitle: String
    let functions: FunctionsSectionState
    let capabilities: ControllerCapabilitiesSummaryState
    let deadZonesLabel: String
    let checkButtonsLabel: String?
    let inspectorLabel: String
    let helpSupportDeviceKey: String?
    let helpSupportLabel: String
    let forgetController: ForgetControllerConfirmation?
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

func controllerPageState(_ inputs: ControllerDetailInputs, words: L10n = .app) -> ControllerPageState {
    let allSlots = inputs.slots + inputs.offlineSlots
    let resolvedId = inputs.facts.resolveSlotId(inputs.slotId, slots: allSlots)
    guard let slot = allSlots.first(where: { $0.id == resolvedId }) else {
        return .missing(title: words.noControllersYet, message: words.wiredOrBluetooth)
    }
    return .loaded(buildControllerDetailState(slot: slot, inputs: inputs, words: words))
}

private func buildControllerDetailState(
    slot: ControllerSlot,
    inputs: ControllerDetailInputs,
    words: L10n
) -> ControllerDetailLoadedState {
    let pathInfo = inputs.facts.inputPaths[slot.id]
    let surface = ControllerSurfaceFacts(
        forwarding: inputs.facts.forwarding,
        inputPaths: inputs.facts.inputPaths,
        directOffers: inputs.facts.directOffers,
        controllerRegistering: inputs.facts.controllerRegistering
    )
    let card = controllerHardwareCard(slot, surface: surface, words: words)
    let matchingOffers = inputs.facts.directOffers
        .filter { $0.name == slot.name }
        .map { directOfferCard($0, words: words) }
    return ControllerDetailLoadedState(
        id: slot.id,
        name: slot.name,
        detailLine: controllerConnectionDetail(slot, path: pathInfo, words: words),
        batteryText: slot.isConnected ? slot.battery.map { batteryChipText($0, words: words) } : nil,
        isConnected: slot.isConnected,
        binding: controllerBindingSummary(slot, registering: inputs.facts.controllerRegistering, words: words),
        path: slot.isConnected ? padPathState(pathInfo, words: words) : nil,
        directOffers: slot.isConnected ? matchingOffers : [],
        thisControllerTitle: words.thisController,
        functions: functionsSection(slot, global: inputs.facts.forwarding, words: words),
        capabilities: ControllerCapabilitiesSummaryState(
            title: words.capabilitiesLabel,
            items: controllerSupportsGlyphs(slot, words: words),
            fallback: words.sticksAndButtons
        ),
        deadZonesLabel: words.deadZonesAndMotion,
        checkButtonsLabel: slot.isConnected && slot.family == .other ? words.checkTheButtons : nil,
        inspectorLabel: words.inspectorTitle,
        helpSupportDeviceKey: helpDeviceKey(slot: slot, pathInfo: pathInfo, inputs: inputs),
        helpSupportLabel: words.helpSupportThisController,
        forgetController: forgetControllerConfirmation(slot, words: words),
        commandSpec: card.commandSpec
    )
}

private func forgetControllerConfirmation(_ slot: ControllerSlot, words: L10n) -> ForgetControllerConfirmation? {
    guard !slot.isConnected else { return nil }
    return ForgetControllerConfirmation(
        slotId: slot.id,
        buttonLabel: words.forgetController,
        title: words.forgetQuestion(slot.name),
        message: words.forgetControllerBody(slot.name),
        confirm: words.forgetController,
        cancel: words.cancel
    )
}

private func helpDeviceKey(slot: ControllerSlot, pathInfo: SlotInputPath?, inputs: ControllerDetailInputs) -> String? {
    guard slot.isConnected, pathInfo?.capturable == true else { return nil }
    return supportTarget(forSlot: slot.id, slots: inputs.slots, paths: inputs.facts.inputPaths).deviceKey
}

private func controllerBindingSummary(
    _ slot: ControllerSlot,
    registering: Bool,
    words: L10n
) -> ControllerBindingSummary {
    let isBound = slot.boundConnectionId != nil
    let boundPc = slot.boundStatus.map { connectionTitle($0) }
    let destination = boundPc ?? words.notBound
    let isStreaming = slot.isConnected && (slot.boundStatus?.live == .connected || slot.boundStatus?.live == .unstable)
    let statusText: String
    let statusTone: Color
    let hasLiveDot: Bool
    if !isBound {
        statusText = words.notBound
        statusTone = DishTheme.muted
        hasLiveDot = false
    } else if !slot.isConnected {
        statusText = words.waitingDestination(destination)
        statusTone = DishTheme.muted
        hasLiveDot = false
    } else if registering || slot.boundStatus?.live == .connecting {
        statusText = words.checkingDestination(destination)
        statusTone = DishTheme.primary
        hasLiveDot = false
    } else if slot.boundStatus?.live == .connected {
        statusText = words.streamingDestination(destination)
        statusTone = DishTheme.onSurface
        hasLiveDot = true
    } else {
        statusText = words.waitingDestination(destination)
        statusTone = DishTheme.muted
        hasLiveDot = false
    }
    return ControllerBindingSummary(
        sectionTitle: words.binding,
        isBound: isBound,
        statusText: statusText,
        statusTone: statusTone,
        hasLiveDot: hasLiveDot,
        destinationName: destination,
        emulatedAs: isBound ? emulatedTypeName(slot.emulation, words: words) : nil,
        isStreaming: isStreaming,
        boundConnectionId: slot.boundConnectionId,
        actionLabel: isBound ? words.openBinding : words.bind,
        actionProminent: !isBound,
        canAct: slot.isConnected || isBound,
        unbindLabel: words.unbind
    )
}
