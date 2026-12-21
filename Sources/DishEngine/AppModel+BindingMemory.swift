// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Combine
import Foundation

/// Bindings survive a restart, as the desktops' standing bindings and
/// Android's Moonlight ones do: a remembered binding is bound again without
/// the user once its pad is attached and its destination is known here (a
/// satellite in the pool, a Moonlight host on record), whichever comes last.
extension AppModel {

    /// Settled, so the pads, the pool and the hosts read are the emitted ones.
    func observeBindingMemory() {
        let pads = input.slotsPublisher.map { _ in () }
        let satellites = wifi.connectionsPublisher.map { _ in () }
        let hosts = moonlight.rememberedHostsPublisher.map { _ in () }
        Publishers.Merge3(pads, satellites, hosts)
            .afterMutationSettles()
            .sink { [weak self] in self?.restoreStandingBindings() }
            .store(in: &cancellables)
    }

    private func restoreStandingBindings() {
        let due = hub.takeDueStandingBindings(
            present: Set(input.slots.map(\.id)),
            satellites: Set(wifi.connections.keys),
            hosts: Set(moonlight.rememberedHosts.map(\.id))
        )
        for standing in due {
            restore(standing)
        }
    }

    /// The pick first, so the bind already carries the type it names.
    private func restore(_ standing: StandingBinding) {
        let key = SlotKey(connectionId: standing.connectionId, slotId: standing.slotId)
        if let type = standing.emulatedType {
            wifi.typeOverrides.setType(type, for: key)
        }
        bind(slotId: standing.slotId, connectionId: standing.connectionId)
    }

    /// Rebuilds the remembered-offline controller list from standing bindings
    /// and stored per-controller preferences/deadzones not currently attached.
    func refreshOfflineSlots() {
        var facts = SlotFactsSnapshot()
        facts.catalogs = wifi.catalogs
        facts.probes = wifi.capabilities
        facts.overrides = wifi.typeOverrides.state
        facts.preferences = slotPreferences.state
        facts.moonlightHostTypes = Dictionary(uniqueKeysWithValues: moonlight.rememberedHosts.map { ($0.id, $0.emulatedType) })
        let nextOffline = composeOfflineSlots(
            connectedIds: Set(slots.map(\.id)),
            connections: connections,
            facts: facts
        )
        if offlineSlots != nextOffline {
            offlineSlots = nextOffline
        }
    }

    func composeOfflineSlots(
        connectedIds: Set<String>,
        connections: [ConnectionSummary],
        facts: SlotFactsSnapshot
    ) -> [ControllerSlot] {
        let standingBySlot = Dictionary(hub.standingBindings().map { ($0.slotId, $0) }, uniquingKeysWith: { first, _ in first })
        let rememberedIds = Set(standingBySlot.keys)
            .union(slotPreferences.state.keys)
            .union(deadzonePreferences.state.keys)
        let absentIds = rememberedIds.filter { slotId in
            !connectedIds.contains(slotId) && !connectedIds.contains(resolveCurrentSlotId(slotId))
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
}
