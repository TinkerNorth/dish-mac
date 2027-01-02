// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Foundation

/// A pad's standing binding to a satellite, as kept across restarts: the
/// satellite's remembered id (its machine id) and the type the user picked,
/// nil for the pad's own. The pad's switches live under their own keys.
struct RememberedSatelliteBinding: Equatable, Codable {
    var slotId: String
    var satelliteId: String
    var emulatedType: Int?
}

/// The satellite bindings under `wifi_binding_list`, one record per pad.
/// Write-through cached in memory so repeated lookups never re-decode JSON
/// from `UserDefaults`; a value that does not read is nothing stored.
final class BindingMemoryStore {
    static let bindingsKey = "wifi_binding_list"

    private let defaults: UserDefaults
    private var cachedBindings: [RememberedSatelliteBinding]?
    private var backingUnreadable = false

    init(defaults: UserDefaults) {
        self.defaults = defaults
    }

    func bindings() -> [RememberedSatelliteBinding] {
        if let cachedBindings {
            return cachedBindings
        }
        let decoded: [RememberedSatelliteBinding]
        switch PersistedJsonStore.loadDefaults([RememberedSatelliteBinding].self, from: defaults, key: Self.bindingsKey) {
        case .absent:
            backingUnreadable = false
            decoded = []
        case let .loaded(list):
            backingUnreadable = false
            decoded = list
        case .unreadable:
            backingUnreadable = true
            decoded = []
        }
        cachedBindings = decoded
        return decoded
    }

    /// The pad's record, replacing whatever it had.
    func remember(_ binding: RememberedSatelliteBinding) {
        write(bindings().filter { $0.slotId != binding.slotId } + [binding])
    }

    func forget(slotId: String) {
        write(bindings().filter { $0.slotId != slotId })
    }

    func forgetSatellite(_ satelliteId: String) {
        write(bindings().filter { $0.satelliteId != satelliteId })
    }

    func migrateSatellite(from oldSatelliteId: String, to newSatelliteId: String) {
        guard oldSatelliteId != newSatelliteId else { return }
        let existing = bindings()
        guard existing.contains(where: { $0.satelliteId == oldSatelliteId }) else { return }
        write(existing.map { binding in
            var copy = binding
            if copy.satelliteId == oldSatelliteId {
                copy.satelliteId = newSatelliteId
            }
            return copy
        })
    }

    func migrate(from oldSlotId: String, to newSlotId: String) {
        guard oldSlotId != newSlotId else { return }
        let existing = bindings()
        guard var carried = existing.first(where: { $0.slotId == oldSlotId }) else { return }
        carried.slotId = newSlotId
        write(existing.filter { $0.slotId != oldSlotId && $0.slotId != newSlotId } + [carried])
    }

    private func write(_ bindings: [RememberedSatelliteBinding]) {
        cachedBindings = bindings
        guard !backingUnreadable else { return }
        defaults.set(try? JSONEncoder().encode(bindings), forKey: Self.bindingsKey)
    }
}
