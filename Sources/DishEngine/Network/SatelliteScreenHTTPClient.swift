// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import Foundation

/// Focused REST client for Protocol 6/7 `/api/screen*` routes: state, sparse writes,
/// app close, Cast targets, ETag library catalog, authenticated artwork, and Cast overlay.
package final class SatelliteScreenHTTPClient: Sendable {

    private let executor: SatelliteHTTPExecutor

    package init(executor: SatelliteHTTPExecutor) {
        self.executor = executor
    }

    /// `GET /api/screen` — authoritative screen, app, sound and stream state.
    func getScreen(
        ip: String,
        port: Int,
        deviceId: String,
        hmacProof: String,
        acceptLanguage: String = SatelliteHTTPExecutor.preferredAcceptLanguage()
    ) async -> ScreenStateReply {
        let raw = await executor.perform(
            path: "/api/screen",
            ip: ip,
            port: port,
            method: "GET",
            deviceId: deviceId,
            hmacProof: hmacProof,
            acceptLanguage: acceptLanguage
        )
        return stampScreenState(raw)
    }

    /// `POST /api/screen` — sparse delta write for app/picture/sound.
    func postScreen(
        ip: String,
        port: Int,
        deviceId: String,
        hmacProof: String,
        delta: ScreenWriteDelta,
        acceptLanguage: String = SatelliteHTTPExecutor.preferredAcceptLanguage()
    ) async -> ScreenStateReply {
        let body = try? JSONEncoder().encode(delta)
        let raw = await executor.perform(
            path: "/api/screen",
            ip: ip,
            port: port,
            method: "POST",
            body: body,
            deviceId: deviceId,
            hmacProof: hmacProof,
            acceptLanguage: acceptLanguage
        )
        return stampScreenState(raw)
    }

    /// `DELETE /api/screen/apps/{id}` (or `?force=true` per D-96) — close a running app.
    func deleteScreenApp(
        ip: String,
        port: Int,
        appId: String,
        force: Bool = false,
        deviceId: String,
        hmacProof: String,
        acceptLanguage: String = SatelliteHTTPExecutor.preferredAcceptLanguage()
    ) async -> ScreenStateReply {
        let encodedId = appId.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? appId
        let query = force ? "?force=true" : ""
        let raw = await executor.perform(
            path: "/api/screen/apps/\(encodedId)\(query)",
            ip: ip,
            port: port,
            method: "DELETE",
            deviceId: deviceId,
            hmacProof: hmacProof,
            acceptLanguage: acceptLanguage
        )
        return stampScreenState(raw)
    }

    /// `GET /api/screen/targets` — Cast devices discovered by the PC.
    func getScreenTargets(
        ip: String,
        port: Int,
        deviceId: String,
        hmacProof: String,
        acceptLanguage: String = SatelliteHTTPExecutor.preferredAcceptLanguage()
    ) async -> ScreenTargetsReply {
        let raw = await executor.perform(
            path: "/api/screen/targets",
            ip: ip,
            port: port,
            method: "GET",
            deviceId: deviceId,
            hmacProof: hmacProof,
            acceptLanguage: acceptLanguage
        )
        let errorBody = executor.decode(RestErrorBody.self, from: raw)
        let targets = raw.status == 200 ? executor.decode(ScreenTargetsResponse.self, from: raw) : nil
        return ScreenTargetsReply(
            response: targets,
            error: nonEmpty(errorBody?.error),
            code: nonEmpty(errorBody?.code),
            httpStatus: raw.status,
            reachable: raw.reachable
        )
    }

    /// `GET /api/screen/library` — full catalog with `If-None-Match` / `304 Not Modified`.
    func getScreenLibrary(
        ip: String,
        port: Int,
        deviceId: String,
        hmacProof: String,
        acceptLanguage: String = SatelliteHTTPExecutor.preferredAcceptLanguage(),
        ifNoneMatch: String? = nil
    ) async -> (response: ScreenLibraryResponse?, etag: String?, notModified: Bool) {
        let raw = await executor.perform(
            path: "/api/screen/library",
            ip: ip,
            port: port,
            method: "GET",
            deviceId: deviceId,
            hmacProof: hmacProof,
            acceptLanguage: acceptLanguage,
            ifNoneMatch: ifNoneMatch
        )
        if raw.status == 304 {
            return (nil, raw.etag ?? ifNoneMatch, true)
        }
        guard raw.status == 200 else { return (nil, nil, false) }
        return (executor.decode(ScreenLibraryResponse.self, from: raw), raw.etag, false)
    }

    /// `GET /api/screen/apps/{id}/art?variant=cover|hero|logo|icon` — offline box art with `If-None-Match`.
    func getScreenAppArt(
        ip: String,
        port: Int,
        appId: String,
        variant: ScreenAppArtVariant = .cover,
        ifNoneMatch: String? = nil,
        deviceId: String,
        hmacProof: String
    ) async -> AppArtFetchResult {
        let encodedId = appId.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? appId
        let raw = await executor.perform(
            path: "/api/screen/apps/\(encodedId)/art?variant=\(variant.rawValue)",
            ip: ip,
            port: port,
            method: "GET",
            deviceId: deviceId,
            hmacProof: hmacProof,
            ifNoneMatch: ifNoneMatch
        )
        if raw.status == 304 {
            return .notModified
        }
        guard raw.status == 200,
              !raw.body.isEmpty,
              raw.body.count <= AppArtValidation.maxBytes,
              AppArtValidation.hasRecognizedImageMagic(raw.body) else
        {
            return .unavailable
        }
        return .image(raw.body, etag: raw.etag)
    }

    /// `POST /api/screen/overlay` — controls the Chromecast receiver telemetry HUD (`off`, `intro`, `pinned`).
    func postScreenOverlay(
        ip: String,
        port: Int,
        mode: ScreenCastOverlayMode,
        deviceId: String,
        hmacProof: String
    ) async -> Bool {
        let body = try? JSONEncoder().encode(ScreenOverlayRequest(overlay: mode))
        let raw = await executor.perform(
            path: "/api/screen/overlay",
            ip: ip,
            port: port,
            method: "POST",
            body: body,
            deviceId: deviceId,
            hmacProof: hmacProof
        )
        return (200 ... 299).contains(raw.status)
    }

    private func stampScreenState(_ raw: SatelliteRawReply) -> ScreenStateReply {
        let errorBody = executor.decode(RestErrorBody.self, from: raw)
        let state = raw.status == 200 ? executor.decode(ScreenStateResponse.self, from: raw) : nil
        return ScreenStateReply(
            state: state,
            error: nonEmpty(errorBody?.error),
            code: nonEmpty(errorBody?.code),
            httpStatus: raw.status,
            reachable: raw.reachable
        )
    }
}
