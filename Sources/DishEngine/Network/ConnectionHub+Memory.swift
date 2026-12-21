// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Foundation

/// A binding remembered from an earlier run, due to be bound again: the pad,
/// its destination and the type the user picked, nil for the pad's own.
struct StandingBinding: Equatable {
    let slotId: String
    let connectionId: String
    let emulatedType: Int?
}

extension ConnectionHub {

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

    /// The standing remembered binding for one slot, if any.
    func rememberedBinding(for slotId: String) -> StandingBinding? {
        standingBindings().first { $0.slotId == slotId }
    }

    /// The remembered bindings to bind now: each of a pad present and unbound
    /// whose destination is known here (a satellite in the pool, a host on
    /// record), each tried once while its pad stays attached. A pad that left
    /// is tried again when it returns.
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

    /// The pads remembered for a connection that it does not carry now: a
    /// Forget drops these too, so its confirmation names them.
    func standingSlotIds(of connectionId: String) -> [String] {
        standingBindings()
            .filter { $0.connectionId == connectionId && bindings[$0.slotId] != connectionId }
            .map(\.slotId)
            .sorted()
    }

    /// Every remembered binding. A Moonlight record keeps the type the pad
    /// was emulated as; it is a pick of its own only where it differs from
    /// the host's.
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
}
