// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import Foundation

extension MoonlightConnectionManager {

    enum CustomProbeOutcome: Equatable {
        case connectedOrUpdated
        case pairingStarted
        case unreachable(address: String)
        case cancelled
    }

    /// Probes a custom Moonlight host (`host[:httpPort]`), updating any already
    /// paired host in place or transitioning straight into Moonlight PIN pairing.
    func probeAndConnectCustom(address: String, httpPort: UInt16) async -> CustomProbeOutcome {
        let httpsPort: UInt16 = httpPort >= 5 ? httpPort &- 5 : MoonlightProtocol.httpsPort
        let probeEndpoint = MoonlightEndpoint(address: address, httpPort: httpPort, httpsPort: httpsPort)
        guard let info = await plainServerInfo(probeEndpoint) else {
            return Task.isCancelled ? .cancelled : .unreachable(address: address)
        }
        guard !Task.isCancelled else { return .cancelled }
        let host = MoonlightHost(
            name: info.hostname.isEmpty ? address : info.hostname,
            address: address,
            httpPort: info.externalPort ?? httpPort,
            httpsPort: info.httpsPort ?? httpsPort,
            uniqueId: info.uniqueId,
            manual: true
        )
        if let existing = matchingPairedRecord(id: host.id, uniqueId: info.uniqueId) {
            let updated = MoonlightHost(
                name: host.name,
                address: existing.address == address ? existing.address : address,
                httpPort: host.httpPort,
                httpsPort: host.httpsPort,
                uniqueId: info.uniqueId.isEmpty ? existing.uniqueId : info.uniqueId,
                manual: true
            )
            rememberPaired(updated, paired: true, answeredUniqueId: updated.uniqueId)
            markVerified(updated.id)
            mergeDiscovered(updated)
            return .connectedOrUpdated
        }
        mergeDiscovered(host)
        rememberInterest(host)
        keepFirstUniqueId(host.id, info)
        guard !Task.isCancelled else { return .cancelled }
        startCustomPairing(host)
        return .pairingStarted
    }

    /// Probes a replacement address for a remembered Moonlight host before
    /// mutating the stored host, bindings, or TLS pin. Never mutates the old
    /// host or its TLS pin when the new endpoint fails or answers as a
    /// different machine.
    func editRememberedAddress(
        hostId: String,
        address: String,
        httpPort: UInt16
    ) async -> (outcome: CustomProbeOutcome, migratedId: String?) {
        let httpsPort: UInt16 = httpPort >= 5 ? httpPort &- 5 : MoonlightProtocol.httpsPort
        let probeEndpoint = MoonlightEndpoint(address: address, httpPort: httpPort, httpsPort: httpsPort)
        guard let info = await plainServerInfo(probeEndpoint) else {
            return (Task.isCancelled ? .cancelled : .unreachable(address: address), nil)
        }
        guard !Task.isCancelled else { return (.cancelled, nil) }
        let existing = store.host(id: hostId)
        let sameMachine = existing?.uniqueId.isEmpty != false
            || info.uniqueId.isEmpty
            || existing?.uniqueId == info.uniqueId
        guard sameMachine else {
            return (.unreachable(address: address), nil)
        }
        let updatedHost = MoonlightHost(
            name: info.hostname.isEmpty ? (existing?.name ?? address) : info.hostname,
            address: address,
            httpPort: info.externalPort ?? httpPort,
            httpsPort: info.httpsPort ?? httpsPort,
            uniqueId: info.uniqueId.isEmpty ? (existing?.uniqueId ?? "") : info.uniqueId,
            manual: true
        )
        let record = migratedHostRecord(updatedHost, existing: existing)
        commitEditedHost(from: hostId, updatedHost: updatedHost, record: record)
        return (.connectedOrUpdated, updatedHost.id)
    }

    private func migratedHostRecord(
        _ host: MoonlightHost,
        existing: RememberedMoonlightHost?
    ) -> RememberedMoonlightHost {
        var record = RememberedMoonlightHost(host: host, paired: existing?.paired ?? false)
        record.lastAppId = existing?.lastAppId ?? ""
        record.lastAppName = existing?.lastAppName ?? ""
        record.emulatedType = existing?.emulatedType ?? Int(MoonlightControllerType.auto)
        return record
    }

    private func commitEditedHost(from oldHostId: String, updatedHost: MoonlightHost, record: RememberedMoonlightHost) {
        let newHostId = updatedHost.id
        if newHostId != oldHostId {
            stopAndDropConnection(hostId: oldHostId)
            gateway.migratePinIfAbsent(from: oldHostId, to: newHostId)
            store.put(record)
            for binding in store.bindings(forHost: oldHostId) {
                var moved = binding
                moved.hostId = newHostId
                store.putBinding(moved)
            }
            store.removeHost(id: oldHostId)
            discoveredHosts.removeAll { $0.id == oldHostId }
            verifiedHostIds.remove(oldHostId)
        } else {
            let endpointChanged = connections[oldHostId].map {
                $0.host.address != updatedHost.address
                    || $0.host.httpPort != updatedHost.httpPort
                    || $0.host.httpsPort != updatedHost.httpsPort
            } ?? false
            if endpointChanged {
                disconnect(hostId: oldHostId)
                connections[oldHostId]?.updateHost(updatedHost)
            }
            store.put(record)
        }
        publishRemembered()
        mergeDiscovered(updatedHost)
        if record.paired {
            markVerified(newHostId)
        }
        retrySessions()
    }

    private func matchingPairedRecord(id: String, uniqueId: String) -> RememberedMoonlightHost? {
        if let byId = store.host(id: id), byId.paired {
            return byId
        }
        if !uniqueId.isEmpty {
            return store.hosts().first { $0.paired && $0.uniqueId == uniqueId }
        }
        return nil
    }
}
