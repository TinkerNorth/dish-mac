// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import Foundation

/// Thin facade composing the three focused Satellite REST clients over one injectable `HTTPTransport`.
package final class HTTPClient: Sendable {

    package let control: SatelliteControlHTTPClient
    package let screen: SatelliteScreenHTTPClient
    package let multiStream: SatelliteMultiStreamHTTPClient

    convenience init(pinVerifier: @escaping PinVerifier) {
        self.init(transport: URLSessionHTTPTransport(pinVerifier: pinVerifier))
    }

    package init(transport: any HTTPTransport) {
        let executor = SatelliteHTTPExecutor(transport: transport)
        control = SatelliteControlHTTPClient(executor: executor)
        screen = SatelliteScreenHTTPClient(executor: executor)
        multiStream = SatelliteMultiStreamHTTPClient(executor: executor)
    }

    // MARK: - Control plane forwarders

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
        await control.putSession(
            ip: ip,
            port: port,
            deviceId: deviceId,
            deviceName: deviceName,
            hmacProof: hmacProof,
            controllers: controllers,
            protocolVersion: protocolVersion,
            mouseControl: mouseControl,
            keyboardControl: keyboardControl,
            clipboard: clipboard,
            screen: screen
        )
    }

    func getSession(ip: String, port: Int, connectionId: String, deviceId: String, hmacProof: String) async -> SessionViewDto {
        await control.getSession(ip: ip, port: port, connectionId: connectionId, deviceId: deviceId, hmacProof: hmacProof)
    }

    @discardableResult
    func deleteSession(ip: String, port: Int, connectionId: String, deviceId: String, hmacProof: String) async -> RestReply {
        await control.deleteSession(ip: ip, port: port, connectionId: connectionId, deviceId: deviceId, hmacProof: hmacProof)
    }

    func putController(
        ip: String,
        port: Int,
        connectionId: String,
        deviceId: String,
        hmacProof: String,
        descriptor: ControllerDescriptor
    ) async -> ControllerPutResponse {
        await control.putController(
            ip: ip,
            port: port,
            connectionId: connectionId,
            deviceId: deviceId,
            hmacProof: hmacProof,
            descriptor: descriptor
        )
    }

    func deleteController(
        ip: String,
        port: Int,
        connectionId: String,
        ctrlIdx: Int,
        deviceId: String,
        hmacProof: String
    ) async -> ControllerPutResponse {
        await control.deleteController(
            ip: ip,
            port: port,
            connectionId: connectionId,
            ctrlIdx: ctrlIdx,
            deviceId: deviceId,
            hmacProof: hmacProof
        )
    }

    @discardableResult
    func unpair(ip: String, port: Int, deviceId: String, hmacProof: String) async -> RestReply {
        await control.unpair(ip: ip, port: port, deviceId: deviceId, hmacProof: hmacProof)
    }

    func getCatalog(ip: String, port: Int) async -> CatalogDTO {
        await control.getCatalog(ip: ip, port: port)
    }

    func getCapabilities(ip: String, port: Int) async -> ServerCapabilitiesDTO {
        await control.getCapabilities(ip: ip, port: port)
    }

    func getConnectionDiagnostics(
        ip: String,
        port: Int,
        connectionId: String,
        deviceId: String,
        hmacProof: String,
        timeout: TimeInterval = HostSnapshotPolicy.timeoutSeconds
    ) async -> HostSnapshotReply {
        await control.getConnectionDiagnostics(
            ip: ip,
            port: port,
            connectionId: connectionId,
            deviceId: deviceId,
            hmacProof: hmacProof,
            timeout: timeout
        )
    }

    func probeHostReachable(ip: String, port: Int) async -> Bool {
        await control.probeHostReachable(ip: ip, port: port)
    }

    // MARK: - Screen forwarders (used by live control-plane tests)

    func getScreen(ip: String, port: Int, deviceId: String, hmacProof: String) async -> ScreenStateReply {
        await screen.getScreen(ip: ip, port: port, deviceId: deviceId, hmacProof: hmacProof)
    }

    func postScreen(ip: String, port: Int, deviceId: String, hmacProof: String, delta: ScreenWriteDelta) async -> ScreenStateReply {
        await screen.postScreen(ip: ip, port: port, deviceId: deviceId, hmacProof: hmacProof, delta: delta)
    }

    func deleteScreenApp(
        ip: String,
        port: Int,
        appId: String,
        force: Bool = false,
        deviceId: String,
        hmacProof: String
    ) async -> ScreenStateReply {
        await screen.deleteScreenApp(ip: ip, port: port, appId: appId, force: force, deviceId: deviceId, hmacProof: hmacProof)
    }

    func getScreenTargets(ip: String, port: Int, deviceId: String, hmacProof: String) async -> ScreenTargetsReply {
        await screen.getScreenTargets(ip: ip, port: port, deviceId: deviceId, hmacProof: hmacProof)
    }
}
