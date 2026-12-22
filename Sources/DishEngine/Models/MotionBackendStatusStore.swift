// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishKernel
import Foundation

/// The satellite's motion word per binding, as the apply results report it.
/// Written by the connection manager after every descriptor PUT, cleared
/// when the binding goes, read by the slot list for the gyro chip.
@MainActor
package final class MotionBackendStatusStore: StateSource<[SlotKey: MotionBackendStatus]> {

    package init() {
        super.init(initial: [:])
    }

    package func statusFor(_ key: SlotKey) -> MotionBackendStatus? {
        state[key]
    }

    package func setStatus(_ status: MotionBackendStatus, for key: SlotKey) {
        updateState { current in
            var next = current
            next[key] = status
            return next
        }
    }

    package func clear(_ key: SlotKey) {
        updateState { current in
            var next = current
            next.removeValue(forKey: key)
            return next
        }
    }

    package func clearConnection(_ connectionId: String) {
        updateState { current in
            current.filter { $0.key.connectionId != connectionId }
        }
    }

    /// Twin-slot swaps preserve recorded motion status across slot ID changes.
    package func migrateSlot(from oldSlotId: String, to newSlotId: String) {
        guard oldSlotId != newSlotId else { return }
        updateState { current in
            let matching = current.filter { $0.key.slotId == oldSlotId }
            guard !matching.isEmpty else { return current }
            var next = current
            for (key, status) in matching {
                next.removeValue(forKey: key)
                next[SlotKey(connectionId: key.connectionId, slotId: newSlotId)] = status
            }
            return next
        }
    }

    /// Address edits that migrate a connection ID preserve recorded motion status.
    package func migrateConnection(from oldConnectionId: String, to newConnectionId: String) {
        guard oldConnectionId != newConnectionId else { return }
        updateState { current in
            let matching = current.filter { $0.key.connectionId == oldConnectionId }
            guard !matching.isEmpty else { return current }
            var next = current
            for (key, status) in matching {
                next.removeValue(forKey: key)
                next[SlotKey(connectionId: newConnectionId, slotId: key.slotId)] = status
            }
            return next
        }
    }
}
