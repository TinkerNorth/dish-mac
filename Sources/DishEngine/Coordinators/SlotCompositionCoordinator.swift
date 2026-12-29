// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore

/// Layer-3 non-`@Observable` coordinator owning live/offline controller slot
/// composition, dead-zone application, input-path projection, and twin-slot migration.
@MainActor
package final class SlotCompositionCoordinator {

    private let runtime: EngineRuntime
    private let controllersStore: ControllersStore
    private let connectionsStore: ConnectionsStore
    private let binding: BindingCoordinator

    init(
        runtime: EngineRuntime,
        controllersStore: ControllersStore,
        connectionsStore: ConnectionsStore,
        binding: BindingCoordinator
    ) {
        self.runtime = runtime
        self.controllersStore = controllersStore
        self.connectionsStore = connectionsStore
        self.binding = binding
    }

    func rebuildSlots(
        gcSlots: [GameControllerInput.Slot],
        connections: [ConnectionSummary],
        bindings: [String: String],
        facts: SlotFactsSnapshot
    ) {
        if !runtime.input.isInSlotBatch {
            guard gcSlots == runtime.input.slots, bindings == runtime.hub.bindings else { return }
            runtime.hub.keepPresent(Set(runtime.input.slots.map(\.id)))
            guard bindings == runtime.hub.bindings else { return }
        }
        var facts = facts
        facts.catalogs = runtime.wifi.catalogs
        facts.probes = runtime.wifi.capabilities
        facts.moonlightHostTypes = Dictionary(uniqueKeysWithValues: runtime.moonlight.rememberedHosts.map { ($0.id, $0.emulatedType) })
        facts.preferences = effectivePreferences(gcSlots: gcSlots, bindings: bindings, facts: facts)
        let nextSlots = composeSlots(gcSlots: gcSlots, connections: connections, bindings: bindings, facts: facts)
        if controllersStore.slots != nextSlots {
            controllersStore.slots = nextSlots
            binding.hooks.onSlotsChanged(nextSlots)
        }
        let nextOffline = composeOfflineSlots(connectedIds: Set(gcSlots.map(\.id)), connections: connections, facts: facts)
        if controllersStore.offlineSlots != nextOffline {
            controllersStore.offlineSlots = nextOffline
        }
        if connectionsStore.connections != connections {
            connectionsStore.connections = connections
        }
        let nextDiscovered = runtime.hub.discoveredConnections
        if connectionsStore.discoveredConnections != nextDiscovered {
            connectionsStore.discoveredConnections = nextDiscovered
        }
        let nextPrefs = boundSlotPreferences(facts.preferences, bindings: bindings)
        if binding.state.boundPreferences != nextPrefs {
            binding.state.boundPreferences = nextPrefs
            binding.hooks.onBoundPreferencesChanged(nextPrefs)
        }
        for (slotId, preference) in facts.preferences {
            runtime.input.paths.setTrackpadPick(preference.touchpad, slotId: slotId)
        }
    }

    func refreshOfflineSlots() {
        var facts = SlotFactsSnapshot()
        facts.catalogs = runtime.wifi.catalogs
        facts.probes = runtime.wifi.capabilities
        facts.overrides = runtime.wifi.typeOverrides.state
        facts.preferences = runtime.prefs.slots.state
        facts.moonlightHostTypes = Dictionary(uniqueKeysWithValues: runtime.moonlight.rememberedHosts.map { ($0.id, $0.emulatedType) })
        let next = composeOfflineSlots(
            connectedIds: Set(controllersStore.slots.map(\.id)),
            connections: connectionsStore.connections,
            facts: facts
        )
        if controllersStore.offlineSlots != next {
            controllersStore.offlineSlots = next
        }
    }

    func applyDeadzones(slots: [GameControllerInput.Slot], stored: [String: DeadzoneSetting]) {
        for slot in slots {
            let zones = stored[slot.id] ?? .defaults
            runtime.input.processor.setDeadzones(deviceId: slot.id, processorZones(zones))
        }
        if controllersStore.detail.deadzones != stored {
            controllersStore.detail.deadzones = stored
            binding.syncBindingPageFacts()
        }
    }

    func applyInputPathFacts(_ facts: [String: SlotInputPath]) {
        if controllersStore.detail.inputPaths != facts {
            controllersStore.detail.inputPaths = facts
        }
        let stripped = facts.mapValues { path -> SlotInputPath in
            var copy = path
            copy.rawReportHz = nil
            copy.lastWrite = nil
            return copy
        }
        if controllersStore.gridFacts.inputPaths != stripped {
            controllersStore.gridFacts.inputPaths = stripped
        }
        for (slotId, path) in facts {
            if let identity = path.logicalIdentity {
                binding.state.slotIdentities[slotId] = identity
            }
        }
        binding.syncBindingPageFacts()
    }

    func handleTwinSlotMigrated(from oldSlotId: String, to newSlotId: String, identity: LogicalPadIdentity) {
        guard oldSlotId != newSlotId else { return }
        var nextAliases = binding.state.slotAliases
        for (key, value) in nextAliases where value == oldSlotId {
            nextAliases[key] = newSlotId
        }
        nextAliases.removeValue(forKey: newSlotId)
        nextAliases[oldSlotId] = newSlotId
        binding.state.slotAliases = nextAliases
        binding.state.slotIdentities[newSlotId] = identity
        let targetSlot = runtime.input.slot(id: newSlotId)
        let capabilities = (targetSlot?.capabilities ?? .none).withAudio(runtime.audio.routes.state[newSlotId]?.function)
        runtime.hub.migrateSlot(from: oldSlotId, to: newSlotId, capabilities: capabilities, family: targetSlot?.family ?? .other)
        runtime.prefs.slots.migrate(from: oldSlotId, to: newSlotId)
        runtime.prefs.deadzones.migrate(from: oldSlotId, to: newSlotId)
        runtime.audio.mutes.migrate(from: oldSlotId, to: newSlotId)
        migrateLastUsedTypes(from: oldSlotId, to: newSlotId)
        if let draft = controllersStore.bindingFacts.draft, draft.slotId == oldSlotId {
            controllersStore.bindingFacts.draft = draft.replacingSlotId(newSlotId)
            binding.refreshCandidate(slots: controllersStore.slots)
        }
        binding.hooks.onSetupMigrateDraft(oldSlotId, newSlotId)
        binding.syncBindingPageFacts()
    }

    private func composeOfflineSlots(
        connectedIds: Set<String>,
        connections: [ConnectionSummary],
        facts: SlotFactsSnapshot
    ) -> [ControllerSlot] {
        let standingBySlot = Dictionary(runtime.hub.standingBindings().map { ($0.slotId, $0) }, uniquingKeysWith: { first, _ in first })
        let rememberedIds = Set(standingBySlot.keys)
            .union(runtime.prefs.slots.state.keys)
            .union(runtime.prefs.deadzones.state.keys)
        let absentIds = rememberedIds.filter { slotId in
            !connectedIds.contains(slotId) && !connectedIds.contains(binding.resolveCurrentSlotId(slotId))
        }.sorted()
        return absentIds.map { slotId in
            let standing = standingBySlot[slotId]
            let boundId = standing?.connectionId
            let boundStatus = boundId.flatMap { cid in connections.first { $0.id == cid } }
            var slot = ControllerSlot(
                id: slotId,
                name: padName(fromSlotId: slotId),
                boundConnectionId: boundId,
                boundStatus: boundStatus,
                capabilities: .none,
                preferences: facts.preferences[slotId] ?? SlotPreferences(),
                isConnected: false
            )
            if let boundId {
                let synthetic = GameControllerInput.Slot(id: slotId, name: slot.name)
                attachBindingFacts(to: &slot, gc: synthetic, connectionId: boundId, facts: facts)
            }
            return slot
        }
    }

    private func migrateLastUsedTypes(from oldSlotId: String, to newSlotId: String) {
        let matching = binding.state.lastUsedEmulateTypes.filter { $0.key.slotId == oldSlotId }
        guard !matching.isEmpty else { return }
        var next = binding.state.lastUsedEmulateTypes
        for (key, type) in matching {
            next.removeValue(forKey: key)
            next[SlotKey(connectionId: key.connectionId, slotId: newSlotId)] = type
        }
        binding.state.lastUsedEmulateTypes = next
    }
}
