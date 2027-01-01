// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import Foundation

/// Owns Satellite HMAC auth material, trust revocation, and support-report
/// live diagnostics snapshot collection extracted from `WifiConnectionManager`.
@MainActor
final class SatelliteAuthAndDiagnostics {

    private struct SnapshotTarget: Sendable {
        let id: String
        let ip: String
        let httpPort: Int
        let connectionId: String
        let deviceId: String
        let proof: String
        let supportsDiagnostics: Bool
    }

    weak var manager: WifiConnectionManager?

    func pairingKeyData(for id: String) async -> Data? {
        guard let manager else { return nil }
        let hex = await manager.store.keyReader.pairingKeyHex(for: id)
        return hex.flatMap(pairingKeyBytes)
    }

    func proofFor(_ id: String) async -> String {
        guard let manager, let key = await pairingKeyData(for: id) else { return "" }
        return SessionCrypto.hmacProofHex(pairingKey: key, deviceId: manager.deviceId)
    }

    func handleTerminalAuth(_ id: String, loud: Bool) {
        guard let manager else { return }
        manager.store.forgetKey(for: id)
        manager.notePairingGap(.refused, for: id)
        manager.reconnectScheduler.clearRetry(id)
        manager.connections[id]?.markDisconnected()
        if loud {
            manager.events.send(.failure(.repairNeeded))
        }
    }

    /// This Mac holds no key for the PC. Only one that is there can be paired, so it is asked whether it is;
    /// a refused TLS pin surfaces as `identityChanged` rather than `Offline` with no action (R4).
    func noteMissingKey(for server: DiscoveredServer) async {
        guard let manager else { return }
        let id = WifiConnection.idFor(server)
        if manager.pairingGaps[id] == nil {
            manager.notePairingGap(.noKey(answered: false), for: id)
        }
        switch await manager.probeReachability(host: server.ip, controlPort: server.httpPort) {
        case .reachable:
            manager.connections[id]?.setIdentityChanged(false)
            if manager.pairingGaps[id] != nil {
                manager.notePairingGap(.noKey(answered: true), for: id)
            }
        case .identityChanged:
            let conn = manager.pooledConnection(for: server)
            conn.setIdentityChanged(true)
            if manager.pairingGaps[id] != nil {
                manager.notePairingGap(.noKey(answered: false), for: id)
            }
        case .unreachable:
            if manager.pairingGaps[id] != nil {
                manager.notePairingGap(.noKey(answered: false), for: id)
            }
        }
    }

    func connectionSnapshots(budget: TimeInterval) async -> [String: HostSnapshotVerdict] {
        guard let manager else { return [:] }
        var targets: [SnapshotTarget] = []
        let currentDeviceId = manager.deviceId
        for conn in manager.connections.values where conn.hasLiveSession {
            guard let connectionId = conn.connectionId else { continue }
            let version = manager.sessionCoordinator.capabilities[conn.id]?.serverVersion ?? ""
            let proof = await proofFor(conn.id)
            targets.append(
                SnapshotTarget(
                    id: conn.id,
                    ip: conn.server.ip,
                    httpPort: conn.server.httpPort,
                    connectionId: connectionId,
                    deviceId: currentDeviceId,
                    proof: proof,
                    supportsDiagnostics: satelliteAnswersDiagnostics(serverVersion: version)
                )
            )
        }
        let client = HTTPClient(pinVerifier: manager.makePinVerifier(), budget: budget)
        return await withTaskGroup(of: (String, HostSnapshotVerdict).self) { group in
            for target in targets {
                group.addTask {
                    guard target.supportsDiagnostics else { return (target.id, .failed(.olderSatellite)) }
                    let reply = await client.getConnectionDiagnostics(
                        ip: target.ip,
                        port: target.httpPort,
                        connectionId: target.connectionId,
                        deviceId: target.deviceId,
                        hmacProof: target.proof
                    )
                    return (target.id, hostSnapshotVerdict(reply))
                }
            }
            var verdicts: [String: HostSnapshotVerdict] = [:]
            for await (id, verdict) in group {
                verdicts[id] = verdict
            }
            return verdicts
        }
    }

    func capabilitiesFacts(_ id: String) -> SatelliteCapabilitiesFacts? {
        guard let manager else { return nil }
        return manager.sessionCoordinator.capabilities[id].map {
            satelliteCapabilitiesFacts($0, catalog: manager.sessionCoordinator.catalogs[id])
        }
    }

    func sessionFacts(_ id: String, records: [String: String]) -> BundleSessionFacts? {
        guard let manager, let conn = manager.connections[id], conn.hasLiveSession else { return nil }
        let slugs = catalogSlugs(manager.sessionCoordinator.catalogs[id])
        let slots = conn.boundSlotIds.compactMap { slotId in
            conn.descriptor(for: slotId).map { descriptor in
                sessionSlot(
                    descriptor,
                    record: records[slotId],
                    answer: manager.sessionCoordinator.applyAnswers.state[SlotKey(connectionId: id, slotId: slotId)],
                    slugs: slugs
                )
            }
        }
        return BundleSessionFacts(
            slots: slots.sorted { $0.index < $1.index },
            ack: conn.lastHeartbeatAck,
            latency: conn.client?.latencySummary() ?? HostSessionFacts.resting(id: id).latency,
            counts: conn.client?.tally.counts() ?? WireCounts()
        )
    }

    private func pairingKeyBytes(_ hex: String) -> Data? {
        guard hex.count == 64, let data = hexDecode(hex), data.count == 32 else { return nil }
        return data
    }
}
