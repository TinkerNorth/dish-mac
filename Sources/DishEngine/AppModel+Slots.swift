// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import Foundation

extension AppModel {

    /// Rebuild the slot list and release bindings whose controller is gone;
    /// their memory stays for the pad's return. The catalogs and probes are
    /// read here; the rest arrived with the emission.
    func rebuildSlots(
        gcSlots: [GameControllerInput.Slot],
        connections: [ConnectionSummary],
        bindings: [String: String],
        facts: SlotFactsSnapshot
    ) {
        if !input.isInSlotBatch {
            guard gcSlots == input.slots, bindings == hub.bindings else { return }
            hub.keepPresent(Set(input.slots.map(\.id)))
            guard bindings == hub.bindings else { return }
        }
        var facts = facts
        facts.catalogs = wifi.catalogs
        facts.probes = wifi.capabilities
        facts.moonlightHostTypes = Dictionary(uniqueKeysWithValues: moonlight.rememberedHosts.map { ($0.id, $0.emulatedType) })
        facts.preferences = effectivePreferences(gcSlots: gcSlots, bindings: bindings, facts: facts)
        let nextSlots = composeSlots(gcSlots: gcSlots, connections: connections, bindings: bindings, facts: facts)
        if slots != nextSlots {
            slots = nextSlots
        }
        let nextOffline = composeOfflineSlots(
            connectedIds: Set(gcSlots.map(\.id)),
            connections: connections,
            facts: facts
        )
        if offlineSlots != nextOffline {
            offlineSlots = nextOffline
        }
        if self.connections != connections {
            self.connections = connections
        }
        let nextDiscovered = hub.discoveredConnections
        if discoveredConnections != nextDiscovered {
            discoveredConnections = nextDiscovered
        }
        let nextPreferences = boundSlotPreferences(facts.preferences, bindings: bindings)
        if boundPreferences != nextPreferences {
            boundPreferences = nextPreferences
        }
        pushTrackpadPicks(facts.preferences)
    }
}
