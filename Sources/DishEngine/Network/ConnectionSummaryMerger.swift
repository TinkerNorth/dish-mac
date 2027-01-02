// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import Foundation

/// Pure physical-machine deduplication and discovered-row projection helpers
/// extracted from `ConnectionHub` (`D-98`).
enum ConnectionSummaryMerger {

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

    static func buildDiscoveredSummaries(
        satellites: [DiscoveredServer],
        moonlightHosts: [MoonlightHost],
        existingConnections: [ConnectionSummary],
        excluding knownIds: Set<String>
    ) -> [ConnectionSummary] {
        let sat = satellites.filter { !knownIds.contains($0.id) }.map {
            ConnectionSummary(
                id: $0.id,
                name: $0.name,
                address: $0.ip,
                udpPort: $0.udpPort,
                live: .found,
                boundSlotId: nil,
                boundSlotIds: [],
                availableProtocols: [.satellite],
                macAddress: normalizeMacAddress($0.macAddress),
                record: .none
            )
        }
        let moon = moonlightHosts.filter { !knownIds.contains($0.id) }.map {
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
                macAddress: normalizeMacAddress($0.macAddress),
                record: .none
            )
        }
        let knownMachines = Set(existingConnections.compactMap(machineIdentityKey))
        let deduplicated = deduplicateSummaries(sat + moon).filter { item in
            guard let key = machineIdentityKey(for: item) else { return true }
            return !knownMachines.contains(key)
        }
        return deduplicated.sorted { $0.recordName < $1.recordName }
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
        let groupPreferred = resolveGroupPreferredProtocol(in: group)
        let ordered = group.sorted {
            priorityRank($0, groupPreferred: groupPreferred) < priorityRank($1, groupPreferred: groupPreferred)
        }
        var winner = ordered[0]
        var detected: Set<HostProtocolKind> = []
        for member in ordered {
            detected.formUnion(member.availableProtocols)
            if winner.macAddress == nil, let mac = normalizeMacAddress(member.macAddress) {
                winner.macAddress = mac
            }
        }
        let canonicalOrder: [HostProtocolKind] = [.satellite, .punktfunk, .moonlight]
        winner.availableProtocols = canonicalOrder.filter { detected.contains($0) }
        winner.preferredProtocol = groupPreferred
        winner.alternateIds = ordered.dropFirst().map(\.id)
        return winner
    }

    /// Reads the unified PC's preferred protocol from whichever row of the group carries one
    /// (preferring a paired row's choice if multiple rows hold distinct values).
    private static func resolveGroupPreferredProtocol(in group: [ConnectionSummary]) -> HostProtocolKind? {
        if let pairedChoice = group.first(where: { $0.record == .paired && $0.preferredProtocol != nil })?.preferredProtocol {
            return pairedChoice
        }
        return group.compactMap(\.preferredProtocol).first
    }

    private static func matchesPreferred(_ item: ConnectionSummary, _ preferred: HostProtocolKind) -> Bool {
        (preferred == .satellite && item.kind == .satellite)
            || (preferred == .punktfunk && item.vendor == .punktfunk)
            || (preferred == .moonlight && item.kind == .moonlight && item.vendor != .punktfunk)
    }

    private static func priorityRank(_ item: ConnectionSummary, groupPreferred: HostProtocolKind?) -> Int {
        let recordOffset = switch item.record {
        case .paired: 0
        case .refused: 25
        case .unpaired: 50
        case .none: 100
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
        if let preferred = groupPreferred, item.record != .none, matchesPreferred(item, preferred) {
            return -10 + protoRank
        }
        return recordOffset + protoRank
    }
}
