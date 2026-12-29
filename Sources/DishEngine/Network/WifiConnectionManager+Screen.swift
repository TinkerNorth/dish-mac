// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import Foundation

/// Authenticated endpoint context for protocol-6 `/api/screen*` calls.
struct ScreenRestTarget {
    let connectionId: String
    let ip: String
    let httpPort: Int
    let deviceId: String
    let hmacProof: String
    let pairingKeyData: Data
    let connection: WifiConnection
}

/// Result of fetching `GET /api/screen/library` with optional ETag revalidation.
typealias ScreenLibraryFetchResult = (response: ScreenLibraryResponse?, etag: String?, notModified: Bool)

extension WifiConnectionManager {

    /// Resolve authenticated REST + pairing-key context for one paired Satellite PC.
    func screenRestTarget(for id: String) async -> ScreenRestTarget? {
        guard let conn = connections[id], let keyData = await pairingKeyData(for: id) else { return nil }
        let did = deviceId
        let proof = SessionCrypto.hmacProofHex(pairingKey: keyData, deviceId: did)
        return ScreenRestTarget(
            connectionId: id,
            ip: conn.server.ip,
            httpPort: conn.server.httpPort,
            deviceId: did,
            hmacProof: proof,
            pairingKeyData: keyData,
            connection: conn
        )
    }

    func fetchScreenState(for id: String) async -> ScreenStateReply? {
        guard let target = await screenRestTarget(for: id) else { return nil }
        let reply = await http.getScreen(
            ip: target.ip,
            port: target.httpPort,
            deviceId: target.deviceId,
            hmacProof: target.hmacProof
        )
        if let state = reply.state {
            target.connection.setLastScreenEpoch(state.epoch)
        }
        return reply
    }

    func writeScreenDelta(for id: String, delta: ScreenWriteDelta) async -> ScreenStateReply? {
        guard let target = await screenRestTarget(for: id) else { return nil }
        let reply = await http.postScreen(
            ip: target.ip,
            port: target.httpPort,
            deviceId: target.deviceId,
            hmacProof: target.hmacProof,
            delta: delta
        )
        if let state = reply.state {
            target.connection.setLastScreenEpoch(state.epoch)
        }
        return reply
    }

    func closeScreenApp(for id: String, appId: String, force: Bool = false) async -> ScreenStateReply? {
        guard let target = await screenRestTarget(for: id) else { return nil }
        let reply = await http.deleteScreenApp(
            ip: target.ip,
            port: target.httpPort,
            appId: appId,
            force: force,
            deviceId: target.deviceId,
            hmacProof: target.hmacProof
        )
        if let state = reply.state {
            target.connection.setLastScreenEpoch(state.epoch)
        }
        return reply
    }

    func fetchScreenTargets(for id: String) async -> ScreenTargetsReply? {
        guard let target = await screenRestTarget(for: id) else { return nil }
        return await http.getScreenTargets(
            ip: target.ip,
            port: target.httpPort,
            deviceId: target.deviceId,
            hmacProof: target.hmacProof
        )
    }

    func fetchScreenLibrary(
        for id: String,
        ifNoneMatch: String? = nil
    ) async -> (response: ScreenLibraryResponse?, etag: String?, notModified: Bool)? {
        guard let target = await screenRestTarget(for: id) else { return nil }
        return await http.getScreenLibrary(
            ip: target.ip,
            port: target.httpPort,
            deviceId: target.deviceId,
            hmacProof: target.hmacProof,
            ifNoneMatch: ifNoneMatch
        )
    }

    func fetchScreenAppArt(
        for id: String,
        appId: String,
        variant: ScreenAppArtVariant = .cover,
        ifNoneMatch: String? = nil
    ) async -> AppArtFetchResult {
        guard let target = await screenRestTarget(for: id) else { return .unavailable }
        return await http.getScreenAppArt(
            ip: target.ip,
            port: target.httpPort,
            appId: appId,
            variant: variant,
            ifNoneMatch: ifNoneMatch,
            deviceId: target.deviceId,
            hmacProof: target.hmacProof
        )
    }

    func setScreenOverlay(for id: String, mode: ScreenCastOverlayMode) async -> Bool {
        guard let target = await screenRestTarget(for: id) else { return false }
        return await http.postScreenOverlay(
            ip: target.ip,
            port: target.httpPort,
            mode: mode,
            deviceId: target.deviceId,
            hmacProof: target.hmacProof
        )
    }

    func sleepHost(for id: String) async -> Bool {
        guard let target = await screenRestTarget(for: id) else { return false }
        return await http.postHostSleep(
            ip: target.ip,
            port: target.httpPort,
            deviceId: target.deviceId,
            hmacProof: target.hmacProof
        )
    }

    /// The key is read once for every proof, and dropped once they are made.
    func signOff(
        _ id: String,
        endpoint: SatelliteEndpoint?,
        close: SessionClose?,
        stopScreenDelta: ScreenWriteDelta? = nil
    ) async {
        let proof = await proofFor(id)
        if let delta = stopScreenDelta, let endpoint, !proof.isEmpty {
            _ = await http.postScreen(
                ip: endpoint.ip,
                port: endpoint.httpPort,
                deviceId: deviceId,
                hmacProof: proof,
                delta: delta
            )
        }
        selfUnpair(endpoint, proof: proof)
        if let close {
            sendClose(close, proof: proof)
        }
        store.forgetKey(for: id)
    }

    func selfUnpair(_ endpoint: SatelliteEndpoint?, proof: String) {
        guard let endpoint, !proof.isEmpty else { return }
        let did = deviceId
        let http = http
        Task.detached(priority: .utility) {
            await http.unpair(ip: endpoint.ip, port: endpoint.httpPort, deviceId: did, hmacProof: proof)
        }
    }

    func rememberedEndpoint(_ id: String) -> SatelliteEndpoint? {
        if let pooled = connections[id] {
            return SatelliteEndpoint(ip: pooled.server.ip, httpPort: pooled.server.httpPort)
        }
        return store.remembered().first { $0.id == id }.map { SatelliteEndpoint(ip: $0.ip, httpPort: $0.httpPort) }
    }
}
