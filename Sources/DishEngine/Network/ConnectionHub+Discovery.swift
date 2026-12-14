// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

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
            return MoonlightDesire.summary(
                host: host,
                phase: conn?.phase ?? .idle,
                roundTripMs: conn?.controlRoundTripMs,
                paired: records[id]?.paired ?? false,
                verified: hosts.verifiedIds.contains(id),
                discovered: hosts.discoveredIds.contains(id),
                boundSlotIds: bindings.filter { $0.value == id }.keys.sorted()
            )
        }
    }

    func buildDiscoveredSummaries(excluding knownIds: Set<String>) -> [ConnectionSummary] {
        let combined = discoveredSatelliteSummaries(excluding: knownIds) + discoveredMoonlightSummaries(excluding: knownIds)
        return combined.sorted { $0.recordName < $1.recordName }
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
                boundSlotIds: []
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
                boundSlotIds: []
            )
        }
    }
}
