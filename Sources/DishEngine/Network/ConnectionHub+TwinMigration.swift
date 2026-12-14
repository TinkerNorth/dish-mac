// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import Foundation

extension ConnectionHub {

    /// Twin-slot identity migration across Standard <-> Direct swaps (D-82):
    /// atomically moves live bindings, satellite slot indices, type overrides,
    /// motion/apply statuses, and remembered standing bindings `oldId -> newId`.
    func migrateSlot(
        from oldId: String,
        to newId: String,
        capabilities: ControllerCapabilities,
        family: PadFamily
    ) {
        guard oldId != newId else { return }
        wifi.typeOverrides.migrateSlot(from: oldId, to: newId)
        wifi.motionStatus.migrateSlot(from: oldId, to: newId)
        wifi.applyAnswers.migrateSlot(from: oldId, to: newId)
        memory.migrate(from: oldId, to: newId)
        if let mb = moonlight?.rememberedBindings.first(where: { $0.slotId == oldId }) {
            moonlight?.forgetBinding(slotId: oldId)
            moonlight?.rememberBinding(slotId: newId, hostId: mb.hostId, controllerType: mb.controllerType)
        }
        if restoreTried.remove(oldId) != nil {
            restoreTried.insert(newId)
        }
        guard let connectionId = bindings[oldId] else { return }
        var updated = bindings
        updated.removeValue(forKey: oldId)
        updated[newId] = connectionId
        bindings = updated
        if !Self.isMoonlight(connectionId), let conn = wifi.get(connectionId) {
            let resolved = wifi.resolveControllerType(for: connectionId, slotId: newId, family: family)
            if conn.controllerIndex(of: oldId) != nil {
                conn.renameSlot(from: oldId, to: newId, capabilities: capabilities, family: family)
                conn.setControllerType(resolved, for: newId)
            } else {
                conn.attachSlot(newId, controllerType: resolved, capabilities: capabilities, family: family)
            }
        }
        remember(slotId: newId, connectionId: connectionId)
        rebuild()
    }
}
