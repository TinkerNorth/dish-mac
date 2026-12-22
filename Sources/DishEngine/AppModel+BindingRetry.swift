// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import Foundation

/// The submitted PC and type stay available for retry after the editor closes.
package struct BindingTarget: Equatable {
    package let connectionId: String
    package let emulation: SlotEmulation

    package init(connectionId: String, emulation: SlotEmulation) {
        self.connectionId = connectionId
        self.emulation = emulation
    }

    func retryChoice(_ original: BindingChoice) -> BindingChoice {
        var next = original
        next.connectionId = connectionId
        next.emulatedType = emulation.isOverride ? emulation.type : nil
        return next
    }
}

struct BindingRollback: Equatable {
    let slotId: String
    let original: BindingChoice
    let wasBound: Bool
    let previousOverride: Int?
    let previousLastUsed: Int?
    let submitted: BindingTarget
}

extension AppModel {

    package func retryBinding(slotId: String, connectionId: String) {
        let resolved = resolveCurrentSlotId(slotId)
        guard let failed = bindingFacts.rejected[resolved], failed.connectionId == connectionId, hub.bindings[resolved] == nil,
              let destination = hub.summary(connectionId), input.slot(id: resolved) != nil else { return }
        if destination.live == .stale {
            pairConnection(connectionId)
            return
        }
        let original = currentChoice(resolved)
        let retry = BindingDraft(slotId: resolved, original: original, initial: failed.retryChoice(original))
        applyBinding(retry)
    }

    func captureBindingRollback(_ key: SlotKey, choice: BindingChoice) -> BindingRollback {
        let catalog = wifi.catalogs[key.connectionId]
        let family = input.slot(id: key.slotId)?.family ?? .other
        let type = emulatedControllerType(override: choice.emulatedType, catalog: catalog, family: family)
        let emulation = SlotEmulation(type: type, isOverride: choice.emulatedType != nil, offered: offerableTypes(in: catalog))
        return BindingRollback(
            slotId: key.slotId,
            original: currentChoice(key.slotId),
            wasBound: hub.bindings[key.slotId] != nil,
            previousOverride: wifi.typeOverrides.typeFor(key),
            previousLastUsed: lastUsedEmulateTypes[key],
            submitted: BindingTarget(connectionId: key.connectionId, emulation: emulation)
        )
    }

    func restoreType(_ rollback: BindingRollback, slotId: String) {
        let key = SlotKey(connectionId: rollback.submitted.connectionId, slotId: slotId)
        writeType(rollback.previousOverride, key: key)
        lastUsedEmulateTypes[key] = rollback.previousLastUsed
    }

    func restoreBinding(_ rollback: BindingRollback, cancelled: Bool) {
        let slotId = resolveCurrentSlotId(rollback.slotId)
        restoreType(rollback, slotId: slotId)
        if cancelled, rollback.wasBound, let previous = rollback.original.connectionId, hub.summary(previous) != nil {
            write(rollback.original, slotId: slotId)
            return
        }
        if cancelled {
            removeBinding(slotId: slotId)
        } else {
            bindingFacts.rejected[slotId] = rollback.submitted
        }
        writeSwitches(rollback.original, slotId: slotId)
        restoreStandingChoice(rollback.original, slotId: slotId)
    }

    private func restoreStandingChoice(_ previous: BindingChoice, slotId: String) {
        guard let id = previous.connectionId, hub.summary(id) != nil else {
            hub.forgetMemory(slotId: slotId)
            return
        }
        hub.restoreTried.insert(slotId)
        if ConnectionHub.isMoonlight(id) {
            hub.rememberOnHost(slotId: slotId, hostId: id, pick: previous.emulatedType)
        } else {
            hub.rememberOnSatellite(slotId: slotId, satelliteId: id, pick: previous.emulatedType)
        }
    }

    func clearForgottenBinding(_ id: String) {
        bindingFacts.rejected = bindingFacts.rejected.filter { $0.value.connectionId != id }
        if let pending = bindingFacts.replaced, pending.submitted.connectionId == id {
            clearUnboundDraft(slotId: resolveCurrentSlotId(pending.slotId))
        } else if let draft = bindingFacts.draft, draft.current.connectionId == id {
            clearUnboundDraft(slotId: resolveCurrentSlotId(draft.slotId))
        }
        lastUsedEmulateTypes = lastUsedEmulateTypes.filter { $0.key.connectionId != id }
    }

    func bindingSlotsChanged(_ slots: [ControllerSlot]) {
        if !bindingFacts.rejected.isEmpty, !input.isInSlotBatch {
            let present = Set(slots.map(\.id))
            let remaining = bindingFacts.rejected.filter { present.contains($0.key) }
            if remaining.count != bindingFacts.rejected.count {
                bindingFacts.rejected = remaining
            }
        }
        refreshCandidate(slots: slots)
    }
}
