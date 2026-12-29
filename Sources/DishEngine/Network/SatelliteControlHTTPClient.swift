// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import Foundation

/// Focused REST client for Satellite session, controller-slot, pairing-unpair,
/// catalog, capabilities, diagnostics, host sleep, and reachability probe routes.
package final class SatelliteControlHTTPClient: Sendable {

    private let executor: SatelliteHTTPExecutor

    package init(executor: SatelliteHTTPExecutor) {
        self.executor = executor
    }

    private struct PutSessionBody: Encodable {
        let deviceId: String
        let deviceName: String
        let protocolVersion: Int
        let hmacProof: String
        let clientFormFactor: String
        let clientPlatform: String
        let controllers: [ControllerDescriptor]
        let hostFeatures: HostFeaturesBody

        struct HostFeaturesBody: Encodable {
            let mouseControl: Bool
            let keyboardControl: Bool?
            let clipboard: Bool?
            let screen: Bool?

            private enum CodingKeys: String, CodingKey { case mouseControl, keyboardControl, clipboard, screen }

            func encode(to encoder: Encoder) throws {
                var container = encoder.container(keyedBy: CodingKeys.self)
                try container.encode(mouseControl, forKey: .mouseControl)
                if let keyboardControl {
                    try container.encode(keyboardControl, forKey: .keyboardControl)
                }
                if let clipboard {
                    try container.encode(clipboard, forKey: .clipboard)
                }
                if let screen {
                    try container.encode(screen, forKey: .screen)
                }
            }
        }
    }

    /// `PUT /api/connections` — declarative session upsert.
    func putSession(
        ip: String,
        port: Int,
        deviceId: String,
        deviceName: String,
        hmacProof: String,
        controllers: [ControllerDescriptor],
        protocolVersion: Int = ProtocolConstants.protocolVersion,
        mouseControl: Bool = false,
        keyboardControl: Bool = false,
        clipboard: Bool = false,
        screen: Bool = false
    ) async -> SessionResponse {
        let body = try? JSONEncoder().encode(PutSessionBody(
            deviceId: deviceId,
            deviceName: deviceName,
            protocolVersion: protocolVersion,
            hmacProof: hmacProof,
            clientFormFactor: "desktop",
            clientPlatform: "macos",
            controllers: controllers,
            hostFeatures: .init(
                mouseControl: mouseControl,
                keyboardControl: keyboardControl ? true : nil,
                clipboard: clipboard ? true : nil,
                screen: screen ? true : nil
            )
        ))
        let raw = await executor.perform(
            path: "/api/connections",
            ip: ip,
            port: port,
            method: "PUT",
            body: body,
            deviceId: deviceId,
            hmacProof: hmacProof
        )
        return stamp(executor.decode(SessionResponse.self, from: raw), raw)
    }

    /// `GET /api/connections/{id}` — reconcile endpoint (applied state + epoch).
    func getSession(
        ip: String,
        port: Int,
        connectionId: String,
        deviceId: String,
        hmacProof: String
    ) async -> SessionViewDto {
        let raw = await executor.perform(
            path: "/api/connections/\(connectionId)",
            ip: ip,
            port: port,
            method: "GET",
            deviceId: deviceId,
            hmacProof: hmacProof
        )
        return stamp(executor.decode(SessionViewDto.self, from: raw), raw)
    }

    /// `DELETE /api/connections/{id}` — graceful close.
    @discardableResult
    func deleteSession(
        ip: String,
        port: Int,
        connectionId: String,
        deviceId: String,
        hmacProof: String
    ) async -> RestReply {
        let raw = await executor.perform(
            path: "/api/connections/\(connectionId)",
            ip: ip,
            port: port,
            method: "DELETE",
            deviceId: deviceId,
            hmacProof: hmacProof
        )
        return ack(raw)
    }

    /// `PUT /api/connections/{id}/controllers/{idx}` — standalone single-descriptor upsert.
    func putController(
        ip: String,
        port: Int,
        connectionId: String,
        deviceId: String,
        hmacProof: String,
        descriptor: ControllerDescriptor
    ) async -> ControllerPutResponse {
        let raw = await executor.perform(
            path: "/api/connections/\(connectionId)/controllers/\(descriptor.ctrlIdx)",
            ip: ip,
            port: port,
            method: "PUT",
            body: try? JSONEncoder().encode(descriptor),
            deviceId: deviceId,
            hmacProof: hmacProof
        )
        return stamp(executor.decode(ControllerPutResponse.self, from: raw), raw)
    }

    /// `DELETE /api/connections/{id}/controllers/{idx}` — removes the slot only.
    func deleteController(
        ip: String,
        port: Int,
        connectionId: String,
        ctrlIdx: Int,
        deviceId: String,
        hmacProof: String
    ) async -> ControllerPutResponse {
        let raw = await executor.perform(
            path: "/api/connections/\(connectionId)/controllers/\(ctrlIdx)",
            ip: ip,
            port: port,
            method: "DELETE",
            deviceId: deviceId,
            hmacProof: hmacProof
        )
        return stamp(executor.decode(ControllerPutResponse.self, from: raw), raw)
    }

    /// `DELETE /api/pair` — client self-unpair.
    @discardableResult
    func unpair(ip: String, port: Int, deviceId: String, hmacProof: String) async -> RestReply {
        let raw = await executor.perform(
            path: "/api/pair",
            ip: ip,
            port: port,
            method: "DELETE",
            deviceId: deviceId,
            hmacProof: hmacProof
        )
        return ack(raw)
    }

    /// `GET /api/catalog` — unauthenticated offered controller-type catalog.
    func getCatalog(ip: String, port: Int) async -> CatalogDTO {
        let raw = await executor.perform(path: "/api/catalog", ip: ip, port: port, method: "GET")
        return executor.decode(CatalogDTO.self, from: raw) ?? CatalogDTO()
    }

    /// `GET /api/server/capabilities` — unauthenticated host capabilities.
    func getCapabilities(ip: String, port: Int) async -> ServerCapabilitiesDTO {
        let raw = await executor.perform(path: "/api/server/capabilities", ip: ip, port: port, method: "GET")
        var out = executor.decode(ServerCapabilitiesDTO.self, from: raw) ?? ServerCapabilitiesDTO()
        out.reachable = raw.reachable && !raw.body.isEmpty
        return out
    }

    /// `GET /api/connections/{id}/diagnostics` — host's own connection diagnostics.
    func getConnectionDiagnostics(
        ip: String,
        port: Int,
        connectionId: String,
        deviceId: String,
        hmacProof: String,
        timeout: TimeInterval = HostSnapshotPolicy.timeoutSeconds
    ) async -> HostSnapshotReply {
        let raw = await executor.perform(
            path: "/api/connections/\(connectionId)/\(HostSnapshotPolicy.routeSuffix)",
            ip: ip,
            port: port,
            method: "GET",
            deviceId: deviceId,
            hmacProof: hmacProof,
            timeout: timeout
        )
        return HostSnapshotReply(status: raw.status, body: raw.body, timedOut: raw.timedOut)
    }

    /// `POST /api/host/sleep` — suspend the PC when `power.sleepAllowed == true`.
    func postHostSleep(ip: String, port: Int, deviceId: String, hmacProof: String) async -> Bool {
        let raw = await executor.perform(
            path: "/api/host/sleep",
            ip: ip,
            port: port,
            method: "POST",
            body: Data("{}".utf8),
            deviceId: deviceId,
            hmacProof: hmacProof
        )
        return (200 ... 299).contains(raw.status)
    }

    /// Lightweight unauthenticated host probe (`GET /api/host` with fallback to `/api/server/capabilities`).
    func probeHostReachable(ip: String, port: Int) async -> Bool {
        let hostRaw = await executor.perform(path: "/api/host", ip: ip, port: port, method: "GET")
        if hostRaw.reachable, hostRaw.status != 404 {
            return true
        }
        let capRaw = await executor.perform(path: "/api/server/capabilities", ip: ip, port: port, method: "GET")
        return capRaw.reachable && (200 ... 299).contains(capRaw.status)
    }

    private func stamp(_ decoded: SessionResponse?, _ raw: SatelliteRawReply) -> SessionResponse {
        var out = decoded ?? SessionResponse()
        out.httpStatus = raw.status
        out.reachable = raw.reachable
        return out
    }

    private func stamp(_ decoded: SessionViewDto?, _ raw: SatelliteRawReply) -> SessionViewDto {
        var out = decoded ?? SessionViewDto()
        out.httpStatus = raw.status
        out.reachable = raw.reachable
        return out
    }

    private func stamp(_ decoded: ControllerPutResponse?, _ raw: SatelliteRawReply) -> ControllerPutResponse {
        var out = decoded ?? ControllerPutResponse()
        out.httpStatus = raw.status
        out.reachable = raw.reachable
        return out
    }

    private func ack(_ raw: SatelliteRawReply) -> RestReply {
        let code = executor.decode(SessionResponse.self, from: raw)?.code ?? ""
        return RestReply(status: raw.status, bodyParsed: raw.reachable, code: code)
    }
}
