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
