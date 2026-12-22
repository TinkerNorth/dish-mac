// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishKernel
import Foundation

/// The user's per-binding "Emulate as" override: (satellite, pad) → catalog
/// type. The picker writes here; the connection layer reads it when it
/// builds the descriptor. Live state for this run, as on the other clients:
/// no override means the pad's family picks its type.
@MainActor
package final class ControllerTypeStore: StateSource<[SlotKey: Int]> {

    package init() {
        super.init(initial: [:])
    }

    package func typeFor(_ key: SlotKey) -> Int? {
        state[key]
    }

    package func setType(_ type: Int, for key: SlotKey) {
        updateState { current in
            var next = current
            next[key] = type
            return next
        }
    }

    /// Back to the family's own type. A no-op for a binding with no override.
    package func clear(_ key: SlotKey) {
        updateState { current in
            var next = current
            next.removeValue(forKey: key)
            return next
        }
    }

    /// Every override under a satellite goes with it when it is forgotten.
    package func clearConnection(_ connectionId: String) {
        updateState { current in
            current.filter { $0.key.connectionId != connectionId }
        }
    }

    /// Twin-slot swaps keep any per-PC emulated type override on the new slot ID.
    package func migrateSlot(from oldSlotId: String, to newSlotId: String) {
        guard oldSlotId != newSlotId else { return }
        updateState { current in
            var next = current
            let matching = next.filter { $0.key.slotId == oldSlotId }
            guard !matching.isEmpty else { return current }
            for (key, type) in matching {
                next.removeValue(forKey: key)
                next[SlotKey(connectionId: key.connectionId, slotId: newSlotId)] = type
            }
            return next
        }
    }

    /// Address edits that migrate a connection ID keep per-PC emulated type overrides.
    package func migrateConnection(from oldConnectionId: String, to newConnectionId: String) {
        guard oldConnectionId != newConnectionId else { return }
        updateState { current in
            let matching = current.filter { $0.key.connectionId == oldConnectionId }
            guard !matching.isEmpty else { return current }
            var next = current
            for (key, type) in matching {
                next.removeValue(forKey: key)
                next[SlotKey(connectionId: newConnectionId, slotId: key.slotId)] = type
            }
            return next
        }
    }
}
