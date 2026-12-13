// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishEngine
import Foundation
import SwiftUI

/// Narrow inputs for `ControllerPage` (V14: never reads `ShellFacts`).
struct ControllerDetailInputs {
    let slotId: String
    let slots: [ControllerSlot]
    let connections: [ConnectionSummary]
    let facts: BindingPageFacts
    let micPermitted: Bool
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

struct ControllerDetailLoadedState: Equatable {
    let id: String
    let name: String
    let detailLine: String
    let batteryText: String?
    let path: PadPathState?
    let functions: FunctionsSectionState
    let matrixTitle: String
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

func controllerPageState(_ inputs: ControllerDetailInputs, words: L10n = .app) -> ControllerPageState {
    guard let slot = inputs.slots.first(where: { $0.id == inputs.slotId }) else {
        return .missing(title: words.noControllersYet, message: words.wiredOrBluetooth)
    }
    let pathInfo = inputs.facts.inputPaths[slot.id]
    let surface = ControllerSurfaceFacts(
        forwarding: inputs.facts.forwarding,
        inputPaths: inputs.facts.inputPaths,
        directOffers: inputs.facts.directOffers,
        controllerRegistering: inputs.facts.controllerRegistering
    )
    let homeCard = homeControllerCard(
        slot,
        inputs: HomeInputs(slots: inputs.slots, connections: inputs.connections, surface: surface, micPermitted: inputs.micPermitted),
        words: words
    )
    let helpDeviceKey = pathInfo?.capturable == true
        ? supportTarget(forSlot: slot.id, slots: inputs.slots, paths: inputs.facts.inputPaths).deviceKey
        : nil
    return .loaded(
        ControllerDetailLoadedState(
            id: slot.id,
            name: slot.name,
            detailLine: padFamilyName(slot.family),
            batteryText: slot.battery.map { batteryChipText($0, words: words) },
            path: padPathState(pathInfo, words: words),
            functions: functionsSection(slot, words: words),
            matrixTitle: words.whatCarries,
            matrix: featureMatrixRows(slot: slot, global: inputs.facts.forwarding, micPermitted: inputs.micPermitted, words: words),
            binding: controllerBindingSummary(slot, words: words),
            deadZonesLabel: words.deadZonesAndMotion,
            checkButtonsLabel: slot.family == .other ? words.checkTheButtons : nil,
            inspectorLabel: words.inspectorTitle,
            helpSupportDeviceKey: helpDeviceKey,
            helpSupportLabel: words.helpSupportThisController,
            commandSpec: homeCard.commandSpec
        )
    )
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
