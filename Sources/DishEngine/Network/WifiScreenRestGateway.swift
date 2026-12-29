// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import Foundation

/// Production `ScreenRestGateway` backed by `WifiConnectionManager` and the typed
/// `SatelliteScreenHTTPClient` / `SatelliteMultiStreamHTTPClient` / `SatelliteControlHTTPClient`.
/// Lives under `Sources/DishEngine/Network/` so `Screen/` stays free of network/auth plumbing.
@MainActor
package final class WifiScreenRestGateway: ScreenRestGateway {

    private let wifi: WifiConnectionManager

    package init(wifi: WifiConnectionManager) {
        self.wifi = wifi
    }

    package func screenRestTarget(for id: String) async -> ScreenRestTarget? {
        guard let conn = wifi.connections[id], let keyData = await wifi.pairingKeyData(for: id) else { return nil }
        let did = wifi.deviceId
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

    package func speaksProtocol8(for id: String) -> Bool {
        (wifi.connections[id]?.settledProtocolVersion ?? 0) >= 8
    }

    package func fetchScreenState(for id: String) async -> ScreenStateReply? {
        guard let target = await screenRestTarget(for: id) else { return nil }
        let reply = await wifi.http.screen.getScreen(
            ip: target.ip,
            port: target.httpPort,
            deviceId: target.deviceId,
            hmacProof: target.hmacProof
        )
        if let state = reply.state {
            target.connection?.setLastScreenEpoch(state.epoch)
        }
        return reply
    }

    package func writeScreenDelta(for id: String, delta: ScreenWriteDelta) async -> ScreenStateReply? {
        guard let target = await screenRestTarget(for: id) else { return nil }
        let reply = await wifi.http.screen.postScreen(
            ip: target.ip,
            port: target.httpPort,
            deviceId: target.deviceId,
            hmacProof: target.hmacProof,
            delta: delta
        )
        if let state = reply.state {
            target.connection?.setLastScreenEpoch(state.epoch)
        }
        return reply
    }

    package func closeScreenApp(for id: String, appId: String, force: Bool) async -> ScreenStateReply? {
        guard let target = await screenRestTarget(for: id) else { return nil }
        let reply = await wifi.http.screen.deleteScreenApp(
            ip: target.ip,
            port: target.httpPort,
            appId: appId,
            force: force,
            deviceId: target.deviceId,
            hmacProof: target.hmacProof
        )
        if let state = reply.state {
            target.connection?.setLastScreenEpoch(state.epoch)
        }
        return reply
    }

    package func fetchScreenTargets(for id: String) async -> ScreenTargetsReply? {
        guard let target = await screenRestTarget(for: id) else { return nil }
        return await wifi.http.screen.getScreenTargets(
            ip: target.ip,
            port: target.httpPort,
            deviceId: target.deviceId,
            hmacProof: target.hmacProof
        )
    }

    package func fetchScreenLibrary(for id: String, ifNoneMatch: String?) async -> ScreenLibraryFetchResult? {
        guard let target = await screenRestTarget(for: id) else { return nil }
        return await wifi.http.screen.getScreenLibrary(
            ip: target.ip,
            port: target.httpPort,
            deviceId: target.deviceId,
            hmacProof: target.hmacProof,
            ifNoneMatch: ifNoneMatch
        )
    }

    package func fetchScreenAppArt(
        for id: String,
        appId: String,
        variant: ScreenAppArtVariant,
        ifNoneMatch: String?
    ) async -> AppArtFetchResult {
        guard let target = await screenRestTarget(for: id) else { return .unavailable }
        return await wifi.http.screen.getScreenAppArt(
            ip: target.ip,
            port: target.httpPort,
            appId: appId,
            variant: variant,
            ifNoneMatch: ifNoneMatch,
            deviceId: target.deviceId,
            hmacProof: target.hmacProof
        )
    }

    package func setScreenOverlay(for id: String, mode: ScreenCastOverlayMode) async -> Bool {
        guard let target = await screenRestTarget(for: id) else { return false }
        return await wifi.http.screen.postScreenOverlay(
            ip: target.ip,
            port: target.httpPort,
            mode: mode,
            deviceId: target.deviceId,
            hmacProof: target.hmacProof
        )
    }

    package func sleepHost(for id: String) async -> Bool {
        guard let target = await screenRestTarget(for: id) else { return false }
        return await wifi.http.control.postHostSleep(
            ip: target.ip,
            port: target.httpPort,
            deviceId: target.deviceId,
            hmacProof: target.hmacProof
        )
    }

    package func createScreenStream(for id: String, request: CreateStreamRequest) async -> MultiStreamReply? {
        guard let target = await screenRestTarget(for: id) else { return nil }
        return await wifi.http.multiStream.postScreenStream(
            ip: target.ip,
            port: target.httpPort,
            request: request,
            deviceId: target.deviceId,
            hmacProof: target.hmacProof
        )
    }

    package func patchScreenStream(for id: String, streamId: UInt32, request: PatchStreamRequest) async -> MultiStreamReply? {
        guard let target = await screenRestTarget(for: id) else { return nil }
        return await wifi.http.multiStream.patchScreenStream(
            ip: target.ip,
            port: target.httpPort,
            streamId: streamId,
            request: request,
            deviceId: target.deviceId,
            hmacProof: target.hmacProof
        )
    }

    package func fetchScreenStreams(for id: String) async -> MultiStreamStreamsReply? {
        guard let target = await screenRestTarget(for: id) else { return nil }
        return await wifi.http.multiStream.getScreenStreams(
            ip: target.ip,
            port: target.httpPort,
            deviceId: target.deviceId,
            hmacProof: target.hmacProof
        )
    }

    package func deleteScreenStream(for id: String, streamId: UInt32, stopApp: Bool) async -> MultiStreamReply? {
        guard let target = await screenRestTarget(for: id) else { return nil }
        return await wifi.http.multiStream.deleteScreenStream(
            ip: target.ip,
            port: target.httpPort,
            streamId: streamId,
            stopApp: stopApp,
            deviceId: target.deviceId,
            hmacProof: target.hmacProof
        )
    }

    package func fetchScreenDisplays(for id: String) async -> MultiStreamDisplaysReply? {
        guard let target = await screenRestTarget(for: id) else { return nil }
        return await wifi.http.multiStream.getScreenDisplays(
            ip: target.ip,
            port: target.httpPort,
            deviceId: target.deviceId,
            hmacProof: target.hmacProof
        )
    }

    package func setStreamInputPolicy(for id: String, streamId: UInt32, mode: StreamInputControlMode) async -> MultiStreamReply? {
        guard let target = await screenRestTarget(for: id) else { return nil }
        return await wifi.http.multiStream.postStreamInputPolicy(
            ip: target.ip,
            port: target.httpPort,
            streamId: streamId,
            mode: mode,
            deviceId: target.deviceId,
            hmacProof: target.hmacProof
        )
    }

    package func setRosterPanicMute(for id: String, muted: Bool) async -> MultiStreamReply? {
        guard let target = await screenRestTarget(for: id) else { return nil }
        return await wifi.http.multiStream.postRosterPanicMute(
            ip: target.ip,
            port: target.httpPort,
            muted: muted,
            deviceId: target.deviceId,
            hmacProof: target.hmacProof
        )
    }
}
