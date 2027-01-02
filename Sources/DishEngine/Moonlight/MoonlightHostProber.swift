// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore

/// Owns plaintext & mutual-TLS `/serverinfo` probing, `/applist`, `/appasset`,
/// custom endpoint probing, and safe address editing extracted from `MoonlightConnectionManager`.
@MainActor
final class MoonlightHostProber {

    private let store: MoonlightHostStore
    private let gateway: MoonlightHostGateway
    private let nonce: () -> String
    weak var manager: MoonlightConnectionManager?

    init(store: MoonlightHostStore, gateway: MoonlightHostGateway, nonce: @escaping () -> String) {
        self.store = store
        self.gateway = gateway
        self.nonce = nonce
    }

    func probe(_ host: MoonlightHost) async -> MoonlightProbe {
        guard let manager else { return .forgotten }
        let epoch = manager.epochOf(host.id)
        let plain = await plainServerInfo(host.endpoint)
        if manager.forgottenSince(host.id, epoch) {
            return .forgotten
        }
        if let plain {
            manager.noteFacts(host.id, plain)
            manager.memory.keepFirstUniqueId(host.id, plain)
            manager.memory.updateLearnedMetadata(hostId: host.id, info: plain)
        }
        let record = store.host(id: host.id).flatMap { ($0.paired || $0.refused) ? $0 : nil }
        guard let plain else { return MoonlightProbe(trust: record == nil ? .unreachable : .remembered) }
        let storedId = record?.uniqueId ?? ""
        if !storedId.isEmpty, !plain.uniqueId.isEmpty, plain.uniqueId != storedId {
            manager.memory.noteTrustRevoked(hostId: host.id)
            return MoonlightProbe(trust: .replaced)
        }
        return await probeOverMutualTls(host, holdsAPairing: record != nil, epoch: epoch)
    }

    func plainServerInfo(_ endpoint: MoonlightEndpoint) async -> MoonlightServerInfo? {
        guard let manager else { return nil }
        let reply = await gateway.getPlain(
            MoonlightUrls.serverInfo(endpoint, tls: false, uniqueId: manager.uniqueId, nonce: nonce()),
            timeout: MoonlightHttpTransport.plainTimeout
        )
        guard reply.ok else { return nil }
        return MoonlightXml.serverInfo(reply.body)
    }

    func fetchAppList(_ host: MoonlightHost) async -> [MoonlightApp]? {
        guard let manager else { return nil }
        let reply = await gateway.getSecure(
            MoonlightUrls.appList(host.endpoint, uniqueId: manager.uniqueId, nonce: nonce()),
            hostId: host.id
        )
        guard reply.ok, let status = MoonlightXml.status(reply.body), status.ok else { return nil }
        return MoonlightXml.appList(reply.body)
    }

    func fetchAppAsset(_ host: MoonlightHost, appId: String) async -> AppArtFetchResult {
        guard let manager else { return .unavailable }
        let reply = await gateway.getSecure(
            MoonlightUrls.appAsset(host.endpoint, uniqueId: manager.uniqueId, appId: appId, nonce: nonce()),
            hostId: host.id
        )
        if reply.status == 304 {
            return .notModified
        }
        guard reply.ok,
              !reply.rawBody.isEmpty,
              reply.rawBody.count <= AppArtValidation.maxBytes,
              AppArtValidation.hasRecognizedImageMagic(reply.rawBody) else
        {
            return .unavailable
        }
        return .image(reply.rawBody, etag: reply.etag)
    }

    func isPaired(_ host: MoonlightHost) async -> Bool {
        guard let manager else { return false }
        let reply = await gateway.getSecure(
            MoonlightUrls.serverInfo(host.endpoint, tls: true, uniqueId: manager.uniqueId, nonce: nonce()),
            hostId: host.id
        )
        guard reply.ok else { return false }
        return MoonlightXml.serverInfo(reply.body)?.paired == true
    }

    func probeAndConnectCustom(address: String, httpPort: UInt16) async -> MoonlightCustomProbeOutcome {
        guard let manager else { return .cancelled }
        let httpsPort: UInt16 = httpPort >= 5 ? httpPort &- 5 : MoonlightProtocol.httpsPort
        let probeEndpoint = MoonlightEndpoint(address: address, httpPort: httpPort, httpsPort: httpsPort)
        guard let info = await plainServerInfo(probeEndpoint) else {
            return Task.isCancelled ? .cancelled : .unreachable(address: address)
        }
        guard !Task.isCancelled else { return .cancelled }
        let resolved = ManualAddressDeduplication.resolveMoonlightHost(
            typedAddress: address,
            httpPort: httpPort,
            httpsPort: httpsPort,
            info: info,
            remembered: store.hosts(),
            discovered: manager.discoveredHosts
        )
        let host = resolved.host
        let newHostId = resolved.canonicalId
        if let existing = resolved.existingRemembered, existing.paired {
            if existing.id != newHostId {
                var moved = RememberedMoonlightHost(host: host, paired: true, refused: false)
                moved.lastAppId = existing.lastAppId
                moved.lastAppName = existing.lastAppName
                moved.emulatedType = existing.emulatedType
                commitEditedHost(from: existing.id, updatedHost: host, record: moved)
                return .migrated(from: existing.id, to: newHostId)
            }
            manager.memory.rememberPaired(host, paired: true, answeredUniqueId: host.uniqueId)
            manager.markVerified(newHostId)
            manager.mergeDiscovered(host)
            return .connectedOrUpdated
        }
        if let existing = resolved.existingRemembered, existing.id != host.id {
            store.removeHost(id: existing.id)
            manager.discoveredHosts.removeAll { $0.id == existing.id }
        }
        manager.mergeDiscovered(host)
        manager.memory.rememberInterest(host)
        manager.memory.keepFirstUniqueId(host.id, info)
        guard !Task.isCancelled else { return .cancelled }
        manager.pairing.startCustomPairing(host)
        return .pairingStarted
    }

    func editRememberedAddress(
        hostId: String,
        address: String,
        httpPort: UInt16
    ) async -> (outcome: MoonlightCustomProbeOutcome, migratedId: String?) {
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
        var record = RememberedMoonlightHost(
            host: updatedHost,
            paired: existing?.paired ?? false,
            refused: existing?.refused ?? false
        )
        record.lastAppId = existing?.lastAppId ?? ""
        record.lastAppName = existing?.lastAppName ?? ""
        record.emulatedType = existing?.emulatedType ?? Int(MoonlightControllerType.auto)
        commitEditedHost(from: hostId, updatedHost: updatedHost, record: record)
        return (.connectedOrUpdated, updatedHost.id)
    }

    private func probeOverMutualTls(_ host: MoonlightHost, holdsAPairing: Bool, epoch: Int) async -> MoonlightProbe {
        guard let manager else { return .forgotten }
        let secure = await gateway.getSecure(
            MoonlightUrls.serverInfo(host.endpoint, tls: true, uniqueId: manager.uniqueId, nonce: nonce()),
            hostId: host.id
        )
        if manager.forgottenSince(host.id, epoch) {
            return .forgotten
        }
        let untrusted: MoonlightTrustState = holdsAPairing ? .trustLost : .notPaired
        guard secure.ok, let info = MoonlightXml.serverInfo(secure.body) else {
            if holdsAPairing {
                manager.memory.noteTrustRevoked(hostId: host.id)
            }
            return MoonlightProbe(trust: untrusted)
        }
        manager.noteFacts(host.id, info)
        guard info.paired else {
            if holdsAPairing {
                manager.memory.noteTrustRevoked(hostId: host.id)
            }
            return MoonlightProbe(trust: untrusted)
        }
        let apps = await fetchAppList(host)
        if manager.forgottenSince(host.id, epoch) {
            return .forgotten
        }
        manager.markVerified(host.id)
        if let apps, manager.hostApps[host.id] != apps {
            manager.hostApps[host.id] = apps
        }
        return MoonlightProbe(
            trust: .paired,
            apps: apps ?? [],
            appsFetched: apps != nil,
            appsFailed: apps == nil,
            currentGame: info.currentGame
        )
    }

    private func commitEditedHost(from oldHostId: String, updatedHost: MoonlightHost, record: RememberedMoonlightHost) {
        guard let manager else { return }
        let newHostId = updatedHost.id
        if newHostId != oldHostId {
            manager.sessions.stopAndDropConnection(hostId: oldHostId)
            gateway.migratePinIfAbsent(from: oldHostId, to: newHostId)
            store.put(record)
            for binding in store.bindings(forHost: oldHostId) {
                var moved = binding
                moved.hostId = newHostId
                store.putBinding(moved)
            }
            store.removeHost(id: oldHostId)
            manager.discoveredHosts.removeAll { $0.id == oldHostId }
            manager.verifiedHostIds.remove(oldHostId)
        } else {
            let endpointChanged = manager.connections[oldHostId].map {
                $0.host.address != updatedHost.address
                    || $0.host.httpPort != updatedHost.httpPort
                    || $0.host.httpsPort != updatedHost.httpsPort
            } ?? false
            if endpointChanged {
                manager.sessions.disconnect(hostId: oldHostId)
                manager.connections[oldHostId]?.updateHost(updatedHost)
            }
            store.put(record)
        }
        manager.memory.publishRemembered()
        manager.mergeDiscovered(updatedHost)
        if record.paired {
            manager.markVerified(newHostId)
        }
        manager.sessions.retrySessions()
    }
}
