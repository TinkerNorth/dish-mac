// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import Foundation

/// Protocol-6 `/api/screen*` routes on `HTTPClient`.
extension HTTPClient {

    /// `GET /api/screen` — authoritative screen, app, sound and stream state.
    func getScreen(
        ip: String,
        port: Int,
        deviceId: String,
        hmacProof: String,
        acceptLanguage: String = HTTPClient.preferredAcceptLanguage()
    ) async -> ScreenStateReply {
        let raw = await perform(
            path: "/api/screen",
            ip: ip,
            port: port,
            method: "GET",
            body: nil,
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
        acceptLanguage: String = HTTPClient.preferredAcceptLanguage()
    ) async -> ScreenStateReply {
        let body = try? JSONEncoder().encode(delta)
        let raw = await perform(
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
        acceptLanguage: String = HTTPClient.preferredAcceptLanguage()
    ) async -> ScreenStateReply {
        let encodedId = appId.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? appId
        let query = force ? "?force=true" : ""
        let raw = await perform(
            path: "/api/screen/apps/\(encodedId)\(query)",
            ip: ip,
            port: port,
            method: "DELETE",
            body: nil,
            deviceId: deviceId,
            hmacProof: hmacProof,
            acceptLanguage: acceptLanguage
        )
        return stampScreenState(raw)
    }

    /// `GET /api/screen/targets` — Cast devices discovered by the PC (polled every 2 s while open).
    func getScreenTargets(
        ip: String,
        port: Int,
        deviceId: String,
        hmacProof: String,
        acceptLanguage: String = HTTPClient.preferredAcceptLanguage()
    ) async -> ScreenTargetsReply {
        let raw = await perform(
            path: "/api/screen/targets",
            ip: ip,
            port: port,
            method: "GET",
            body: nil,
            deviceId: deviceId,
            hmacProof: hmacProof,
            acceptLanguage: acceptLanguage
        )
        let errorBody = decode(RestErrorBody.self, from: raw)
        let targets = raw.status == 200 ? decode(ScreenTargetsResponse.self, from: raw) : nil
        return ScreenTargetsReply(
            response: targets,
            error: nonEmpty(errorBody?.error),
            code: nonEmpty(errorBody?.code),
            httpStatus: raw.status,
            reachable: raw.reachable
        )
    }

    static func preferredAcceptLanguage() -> String {
        Locale.preferredLanguages.first ?? "en"
    }

    private func stampScreenState(_ raw: RawReply) -> ScreenStateReply {
        let errorBody = decode(RestErrorBody.self, from: raw)
        let state = raw.status == 200 ? decode(ScreenStateResponse.self, from: raw) : nil
        return ScreenStateReply(
            state: state,
            error: nonEmpty(errorBody?.error),
            code: nonEmpty(errorBody?.code),
            httpStatus: raw.status,
            reachable: raw.reachable
        )
    }
}
