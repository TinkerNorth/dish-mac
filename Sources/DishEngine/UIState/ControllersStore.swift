// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import Observation

/// Value slice bundling controller detail maps so `ControllersStore` stays `<= 12` stored props.
package struct ControllerDetailSlice: Equatable {
    package var deadzones: [String: DeadzoneSetting] = [:]
    package var inputPaths: [String: SlotInputPath] = [:]

    package init() {}
}

/// Thin `@Observable` UI store for attached & offline controllers, bindings,
/// dead zones, input-path switching, and mic status (`9 <= 12` flat stored properties).
@MainActor
@Observable
package final class ControllersStore {

    package internal(set) var slots: [ControllerSlot] = []
    package internal(set) var offlineSlots: [ControllerSlot] = []
    package internal(set) var bindingFacts = BindingFacts()
    package internal(set) var gridFacts = ControllerSurfaceFacts()
    package internal(set) var bindingPageFacts = BindingPageFacts()
    package internal(set) var micIndicator = MicIndicatorState.hidden
    package internal(set) var micPermitted = true
    package internal(set) var detail = ControllerDetailSlice()

    @ObservationIgnored weak var container: AppContainer?

    package init() {}
}

package extension ControllersStore {

    func bind(slotId: String, connectionId: String) {
        container?.coordinators.binding.bind(slotId: slotId, connectionId: connectionId)
    }

    func unbind(slotId: String) {
        container?.coordinators.binding.unbind(slotId: slotId)
    }

    func unbindFromDraft() {
        container?.coordinators.binding.unbindFromDraft()
    }

    func undoUnbindAndBind(slotId: String, connectionId: String) {
        container?.coordinators.binding.undoUnbindAndBind(slotId: slotId, connectionId: connectionId)
    }

    func forgetController(slotId: String) {
        container?.coordinators.binding.forgetController(slotId: slotId)
    }

    func editBinding(_ event: BindingDraftEvent) {
        container?.coordinators.binding.editBinding(event)
    }

    func applyBinding(_ draft: BindingDraft) {
        container?.coordinators.binding.applyBinding(draft)
    }

    func cancelApply() {
        container?.coordinators.binding.cancelApply()
    }

    func dismissApply() {
        container?.coordinators.binding.dismissApply()
    }

    func retryBinding(slotId: String, connectionId: String) {
        container?.coordinators.binding.retryBinding(slotId: slotId, connectionId: connectionId)
    }

    func setSlotSwitch(_ feature: SlotSwitch, on: Bool, slotId: String) {
        container?.coordinators.binding.setSlotSwitch(feature, on: on, slotId: slotId)
    }

    func setSlotLightbarMode(_ mode: LightbarMode, slotId: String) {
        container?.coordinators.binding.setSlotLightbarMode(mode, slotId: slotId)
    }

    func setTouchpadPick(_ pick: TouchpadPick, slotId: String) {
        container?.coordinators.binding.setTouchpadPick(pick, slotId: slotId)
    }

    func setMicMuted(_ muted: Bool, slotId: String) {
        container?.coordinators.binding.setMicMuted(muted, slotId: slotId)
    }

    func toggleAllMics() {
        container?.coordinators.binding.toggleAllMics()
    }

    func setStickDeadzone(percent: Int, slotId: String) {
        container?.coordinators.binding.setStickDeadzone(percent: percent, slotId: slotId)
    }

    func setTriggerDeadzone(percent: Int, slotId: String) {
        container?.coordinators.binding.setTriggerDeadzone(percent: percent, slotId: slotId)
    }

    func resetDeadzones(slotId: String) {
        container?.coordinators.binding.resetDeadzones(slotId: slotId)
    }

    @discardableResult
    func pickInputPath(slotId: String, _ source: InputSource) -> Bool {
        container?.coordinators.binding.pickInputPath(slotId: slotId, source) ?? false
    }

    func retryDirectClaim(slotId: String) {
        container?.coordinators.binding.retryDirectClaim(slotId: slotId)
    }

    func startInputCheck(slotId: String) {
        container?.coordinators.binding.startInputCheck(slotId: slotId)
    }

    func pauseEditBindingDiscovery() {
        container?.coordinators.lifecycle.pauseEditBindingDiscovery()
    }
}
