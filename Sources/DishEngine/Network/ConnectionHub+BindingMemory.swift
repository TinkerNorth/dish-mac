// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore

/// A binding remembered from an earlier run, due to be bound again: the pad,
/// its destination and the type the user picked, nil for the pad's own.
struct StandingBinding: Equatable {
    let slotId: String
    let connectionId: String
    let emulatedType: Int?
}

extension ConnectionHub {

    func summary(_ id: String) -> ConnectionSummary? {
        connections.first { $0.id == id || $0.alternateIds.contains(id) }
    }

    static func isMoonlight(_ connectionId: String) -> Bool {
        connectionId.hasPrefix(MoonlightHostStore.idPrefix)
    }

    static func deduplicateSummaries(_ items: [ConnectionSummary]) -> [ConnectionSummary] {
        ConnectionSummaryMerger.deduplicateSummaries(items)
    }

    func moonlightSummaries() -> [ConnectionSummary] {
        let records = Dictionary(uniqueKeysWithValues: hosts.remembered.map { ($0.id, $0) })
        let ids = Set(hosts.pool.keys).union(records.keys)
        return ids.compactMap { id in
            let conn = hosts.pool[id]
            guard let host = conn?.host ?? records[id]?.host else { return nil }
            let resolvedMac = normalizeMacAddress(host.macAddress)
                ?? normalizeMacAddress(records[id]?.macAddress)
                ?? store.macAddress(for: id)
            var sum = MoonlightDesire.summary(
                host: host,
                phase: conn?.phase ?? .idle,
                paired: records[id]?.paired ?? false,
                refused: records[id]?.refused ?? false,
                verified: hosts.verifiedIds.contains(id),
                discovered: hosts.discoveredIds.contains(id),
                boundSlotIds: bindings.filter { $0.value == id }.keys.sorted()
            )
            sum.macAddress = resolvedMac
            sum.preferredProtocol = store.preferredProtocol(for: id)
            return sum
        }
    }

    func buildDiscoveredSummaries(excluding knownIds: Set<String>) -> [ConnectionSummary] {
        ConnectionSummaryMerger.buildDiscoveredSummaries(
            satellites: wifi.discoveredServers,
            moonlightHosts: hosts.discovered,
            existingConnections: connections,
            excluding: knownIds
        )
    }

    // MARK: - Standing Binding Memory

    /// One record per pad, of one kind: a satellite's in `wifi_binding_list`,
    /// a host's in `moonlight_binding_list`, so a pad that moved between the
    /// kinds is never restored to both.
    func remember(slotId: String, connectionId: String) {
        let pick = wifi.typeOverrides.typeFor(SlotKey(connectionId: connectionId, slotId: slotId))
        if Self.isMoonlight(connectionId) {
            rememberOnHost(slotId: slotId, hostId: connectionId, pick: pick)
        } else {
            rememberOnSatellite(slotId: slotId, satelliteId: connectionId, pick: pick)
        }
    }

    func rememberOnSatellite(slotId: String, satelliteId: String, pick: Int?) {
        memory.remember(RememberedSatelliteBinding(slotId: slotId, satelliteId: satelliteId, emulatedType: pick))
        moonlight?.forgetBinding(slotId: slotId)
    }

    /// The host's record keeps the type the pad is emulated as: the pick, else the host's own.
    func rememberOnHost(slotId: String, hostId: String, pick: Int?) {
        memory.forget(slotId: slotId)
        guard let moonlight else { return }
        let hostType = Int(moonlight.rememberedEmulatedType(hostId: hostId))
        moonlight.rememberBinding(slotId: slotId, hostId: hostId, controllerType: pick ?? hostType)
    }

    func forgetMemory(slotId: String) {
        memory.forget(slotId: slotId)
        moonlight?.forgetBinding(slotId: slotId)
    }

    func rememberedBinding(for slotId: String) -> StandingBinding? {
        standingBindings().first { $0.slotId == slotId }
    }

    func takeDueStandingBindings(present: Set<String>, satellites: Set<String>, hosts: Set<String>) -> [StandingBinding] {
        restoreTried.formIntersection(present)
        let known = satellites.union(hosts)
        let due = standingBindings().filter { standing in
            let waiting = present.contains(standing.slotId) && bindings[standing.slotId] == nil
            return waiting && !restoreTried.contains(standing.slotId) && known.contains(standing.connectionId)
        }
        restoreTried.formUnion(due.map(\.slotId))
        return due
    }

    func standingSlotIds(of connectionId: String) -> [String] {
        standingBindings()
            .filter { $0.connectionId == connectionId && bindings[$0.slotId] != connectionId }
            .map(\.slotId)
            .sorted()
    }

    func standingBindings() -> [StandingBinding] {
        let satellites = memory.bindings().map(standingBinding)
        let hosts = (moonlight?.rememberedBindings ?? []).map(standingBinding)
        return satellites + hosts
    }

    private func standingBinding(_ record: RememberedSatelliteBinding) -> StandingBinding {
        StandingBinding(slotId: record.slotId, connectionId: record.satelliteId, emulatedType: record.emulatedType)
    }

    private func standingBinding(_ record: RememberedMoonlightBinding) -> StandingBinding {
        let hostType = moonlight.map { Int($0.rememberedEmulatedType(hostId: record.hostId)) }
        let pick = record.controllerType == hostType ? nil : record.controllerType
        return StandingBinding(slotId: record.slotId, connectionId: record.hostId, emulatedType: pick)
    }

    // MARK: - Twin-Slot Identity Migration (D-82)

    /// Atomically moves live bindings, satellite slot indices, type overrides,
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
