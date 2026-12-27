// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import Foundation

extension ConnectionHub {

    func summary(_ id: String) -> ConnectionSummary? {
        connections.first { $0.id == id }
    }

    static func isMoonlight(_ connectionId: String) -> Bool {
        connectionId.hasPrefix(MoonlightHostStore.idPrefix)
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
        let sat = discoveredSatelliteSummaries(excluding: knownIds)
        let moon = discoveredMoonlightSummaries(excluding: knownIds)
        let knownMachines = Set(connections.compactMap { Self.machineIdentityKey(for: $0) })
        let deduplicated = Self.deduplicateSummaries(sat + moon)
            .filter { item in
                guard let key = Self.machineIdentityKey(for: item) else { return true }
                return !knownMachines.contains(key)
            }
        return deduplicated.sorted { $0.recordName < $1.recordName }
    }

    /// Merges discovered & remembered entries that advertise multiple protocols on
    /// the same physical PC (matched by normalized MAC address or LAN IPv4),
    /// keeping ONE PC card and recording all detected `availableProtocols` (D-98).
    /// Priority: paired/remembered first, else user `preferredProtocol`, else
    /// `Satellite > Punktfunk > Apollo/Vibepollo > Sunshine/Wolf`.
    static func deduplicateSummaries(_ items: [ConnectionSummary]) -> [ConnectionSummary] {
        var groups: [[ConnectionSummary]] = []
        for item in items {
            if let idx = groups.firstIndex(where: { group in group.contains { samePhysicalMachine($0, item) } }) {
                groups[idx].append(item)
            } else {
                groups.append([item])
            }
        }
        return groups.compactMap(mergeMachineGroup)
    }

    private static func samePhysicalMachine(_ lhs: ConnectionSummary, _ rhs: ConnectionSummary) -> Bool {
        if let macA = normalizeMacAddress(lhs.macAddress),
           let macB = normalizeMacAddress(rhs.macAddress),
           macA == macB
        {
            return true
        }
        let ipA = lhs.address.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let ipB = rhs.address.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return !ipA.isEmpty && ipA == ipB
    }

    private static func machineIdentityKey(for item: ConnectionSummary) -> String? {
        if let mac = normalizeMacAddress(item.macAddress) {
            return "mac:\(mac)"
        }
        let ip = item.address.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return ip.isEmpty ? nil : "ip:\(ip)"
    }

    private static func mergeMachineGroup(_ group: [ConnectionSummary]) -> ConnectionSummary? {
        guard !group.isEmpty else { return nil }
        if group.count == 1 {
            return group[0]
        }
        let ordered = group.sorted { priorityRank($0) < priorityRank($1) }
        var winner = ordered[0]
        var protos: [HostProtocolKind] = []
        for member in ordered {
            for proto in member.availableProtocols where !protos.contains(proto) {
                protos.append(proto)
            }
            if winner.macAddress == nil, let mac = normalizeMacAddress(member.macAddress) {
                winner.macAddress = mac
            }
        }
        winner.availableProtocols = protos
        return winner
    }

    private static func priorityRank(_ item: ConnectionSummary) -> Int {
        let isPaired = item.live != .found
        let pairedOffset = isPaired ? 0 : 100
        if let preferred = item.preferredProtocol {
            let matchesPreferred = (preferred == .satellite && item.kind == .satellite)
                || (preferred == .punktfunk && item.vendor == .punktfunk)
                || (preferred == .moonlight && item.kind == .moonlight && item.vendor != .punktfunk)
            if matchesPreferred {
                return pairedOffset - 10
            }
        }
        let protoRank = switch item.kind {
        case .satellite:
            0
        case .moonlight:
            switch item.vendor {
            case .punktfunk: 1
            case .apollo, .vibepollo: 2
            case .sunshine, .wolf, .moonlightHost, nil: 3
            }
        case .bluetooth:
            4
        }
        return pairedOffset + protoRank
    }

    private func discoveredSatelliteSummaries(excluding knownIds: Set<String>) -> [ConnectionSummary] {
        wifi.discoveredServers.filter { !knownIds.contains($0.id) }.map {
            ConnectionSummary(
                id: $0.id,
                name: $0.name,
                address: $0.ip,
                udpPort: $0.udpPort,
                live: .found,
                boundSlotId: nil,
                boundSlotIds: [],
                availableProtocols: [.satellite],
                macAddress: normalizeMacAddress($0.macAddress)
            )
        }
    }

    private func discoveredMoonlightSummaries(excluding knownIds: Set<String>) -> [ConnectionSummary] {
        hosts.discovered.filter { !knownIds.contains($0.id) }.map {
            ConnectionSummary(
                id: $0.id,
                name: $0.name.isEmpty ? $0.address : $0.name,
                address: $0.address,
                live: .found,
                boundSlotId: nil,
                kind: .moonlight,
                boundSlotIds: [],
                availableProtocols: [$0.vendor == .punktfunk ? .punktfunk : .moonlight],
                vendor: $0.vendor,
                macAddress: normalizeMacAddress($0.macAddress)
            )
        }
    }
}
