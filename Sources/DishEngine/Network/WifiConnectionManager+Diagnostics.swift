// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import Foundation

/// What a support report reads of each satellite: the host's own view of
/// the connection, asked once per live link, and the client's own view of
/// the session. Asking changes nothing: a refusal here is a fact for the
/// file, never a reason to drop the key.
extension WifiConnectionManager {

    private struct SnapshotTarget: Sendable {
        let id: String
        let ip: String
        let httpPort: Int
        let connectionId: String
        let deviceId: String
        let proof: String
        let supportsDiagnostics: Bool
    }

    /// Every live link asked at once, each within `timeout`; a link with no
    /// session is not asked.
    func connectionSnapshots(timeout: TimeInterval = HostSnapshotPolicy.timeoutSeconds) async -> [String: HostSnapshotVerdict] {
        var targets: [SnapshotTarget] = []
        let currentDeviceId = deviceId
        for conn in connections.values where conn.hasLiveSession {
            guard let connectionId = conn.connectionId else { continue }
            let version = capabilities[conn.id]?.serverVersion ?? ""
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
        let client = http
        return await withTaskGroup(of: (String, HostSnapshotVerdict).self) { group in
            for target in targets {
                group.addTask {
                    guard target.supportsDiagnostics else { return (target.id, .failed(.olderSatellite)) }
                    let reply = await client.getConnectionDiagnostics(
                        ip: target.ip,
                        port: target.httpPort,
                        connectionId: target.connectionId,
                        deviceId: target.deviceId,
                        hmacProof: target.proof,
                        timeout: timeout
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

    /// The satellite's capabilities and catalog as last fetched, for the
    /// stand-in; nil for a satellite never probed.
    func capabilitiesFacts(_ id: String) -> SatelliteCapabilitiesFacts? {
        capabilities[id].map { satelliteCapabilitiesFacts($0, catalog: catalogs[id]) }
    }

    /// The client's own view of the session; nil while there is none.
    /// `records` names each slot's controller record by slot id.
    func sessionFacts(_ id: String, records: [String: String]) -> BundleSessionFacts? {
        guard let conn = connections[id], conn.hasLiveSession else { return nil }
        let slugs = catalogSlugs(catalogs[id])
        let slots = conn.boundSlotIds.compactMap { slotId in
            conn.descriptor(for: slotId).map { descriptor in
                sessionSlot(
                    descriptor,
                    record: records[slotId],
                    answer: applyAnswers.state[SlotKey(connectionId: id, slotId: slotId)],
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
}

/// The catalog's slug for each type it offers.
func catalogSlugs(_ catalog: CatalogDTO?) -> [Int: String] {
    Dictionary((catalog?.controllerTypes ?? []).map { ($0.id, $0.slug) }) { first, _ in first }
}

/// One slot as asked and as answered; the answer's fields are nil until the
/// satellite gave one.
func sessionSlot(_ descriptor: ControllerDescriptor, record: String?, answer: SlotApplyAnswer?, slugs: [Int: String]) -> BundleSessionSlot {
    BundleSessionSlot(
        index: descriptor.ctrlIdx,
        record: record,
        requestedType: controllerTypeName(Int(descriptor.type), slugs: slugs),
        appliedType: answer.map { controllerTypeName($0.appliedType, slugs: slugs) },
        backend: answer?.backend,
        result: answer?.result,
        touchpadMode: descriptor.touchpadMode.wireName
    )
}
