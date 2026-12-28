// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import Foundation

/// Stamped reply from Protocol 8 `/api/screen/streams*` endpoints (carrying
/// structured v8 error envelope such as `409 VIRTUAL_DISPLAY_LIMIT_REACHED`).
struct MultiStreamReply: Equatable, Sendable {
    var state: ScreenStateResponse?
    var errorEnvelope: MultiStreamErrorEnvelope?
    var httpStatus = 0
    var reachable = false

    var error: String? {
        nonEmpty(errorEnvelope?.error)
    }

    var code: String? {
        nonEmpty(errorEnvelope?.code)
    }

    var forbidden: Bool {
        httpStatus == 403
    }
}

/// Stamped reply from Protocol 8 `GET /api/screen/displays`.
struct MultiStreamDisplaysReply: Equatable, Sendable {
    var response: MultiStreamDisplaysResponse?
    var error: String?
    var code: String?
    var httpStatus = 0
    var reachable = false
}

/// Protocol 8 Multi-Stream REST routes on `HTTPClient` (D-106).
extension HTTPClient {

    /// `POST /api/screen/streams` — join an existing screen or create a virtual screen.
    func postScreenStream(
        ip: String,
        port: Int,
        request: CreateStreamRequest,
        deviceId: String,
        hmacProof: String,
        acceptLanguage: String = HTTPClient.preferredAcceptLanguage()
    ) async -> MultiStreamReply {
        let body = try? JSONEncoder().encode(request)
        let raw = await perform(
            path: "/api/screen/streams",
            ip: ip,
            port: port,
            method: "POST",
            body: body,
            deviceId: deviceId,
            hmacProof: hmacProof,
            acceptLanguage: acceptLanguage
        )
        return stampMultiStream(raw)
    }

    /// `PATCH /api/screen/streams/:id` — mutate per-stream settings, display, or audio without disturbing siblings.
    func patchScreenStream(
        ip: String,
        port: Int,
        streamId: UInt32,
        request: PatchStreamRequest,
        deviceId: String,
        hmacProof: String,
        acceptLanguage: String = HTTPClient.preferredAcceptLanguage()
    ) async -> MultiStreamReply {
        let body = try? JSONEncoder().encode(request)
        let raw = await perform(
            path: "/api/screen/streams/\(streamId)",
            ip: ip,
            port: port,
            method: "PATCH",
            body: body,
            deviceId: deviceId,
            hmacProof: hmacProof,
            acceptLanguage: acceptLanguage
        )
        return stampMultiStream(raw)
    }

    /// `DELETE /api/screen/streams/:id` — leave own stream or (Admin) remove a sibling viewer.
    func deleteScreenStream(
        ip: String,
        port: Int,
        streamId: UInt32,
        deviceId: String,
        hmacProof: String,
        acceptLanguage: String = HTTPClient.preferredAcceptLanguage()
    ) async -> MultiStreamReply {
        let raw = await perform(
            path: "/api/screen/streams/\(streamId)",
            ip: ip,
            port: port,
            method: "DELETE",
            body: nil,
            deviceId: deviceId,
            hmacProof: hmacProof,
            acceptLanguage: acceptLanguage
        )
        return stampMultiStream(raw)
    }

    /// `GET /api/screen/displays` — list physical/virtual displays and truthful driver availability.
    func getScreenDisplays(
        ip: String,
        port: Int,
        deviceId: String,
        hmacProof: String,
        acceptLanguage: String = HTTPClient.preferredAcceptLanguage()
    ) async -> MultiStreamDisplaysReply {
        let raw = await perform(
            path: "/api/screen/displays",
            ip: ip,
            port: port,
            method: "GET",
            body: nil,
            deviceId: deviceId,
            hmacProof: hmacProof,
            acceptLanguage: acceptLanguage
        )
        let errorBody = decode(RestErrorBody.self, from: raw)
        let decoded = raw.status == 200 ? decode(MultiStreamDisplaysResponse.self, from: raw) : nil
        return MultiStreamDisplaysReply(
            response: decoded,
            error: nonEmpty(errorBody?.error),
            code: nonEmpty(errorBody?.code),
            httpStatus: raw.status,
            reachable: raw.reachable
        )
    }

    /// `POST /api/screen/streams/:id/input-policy` — Admin update of a viewer's input mode.
    func postStreamInputPolicy(
        ip: String,
        port: Int,
        streamId: UInt32,
        mode: StreamInputControlMode,
        deviceId: String,
        hmacProof: String,
        acceptLanguage: String = HTTPClient.preferredAcceptLanguage()
    ) async -> MultiStreamReply {
        let body = try? JSONEncoder().encode(StreamInputPolicyRequest(inputMode: mode))
        let raw = await perform(
            path: "/api/screen/streams/\(streamId)/input-policy",
            ip: ip,
            port: port,
            method: "POST",
            body: body,
            deviceId: deviceId,
            hmacProof: hmacProof,
            acceptLanguage: acceptLanguage
        )
        return stampMultiStream(raw)
    }

    /// `POST /api/screen/roster/panic-mute` — Admin toggle pausing all guest input immediately.
    func postRosterPanicMute(
        ip: String,
        port: Int,
        muted: Bool,
        deviceId: String,
        hmacProof: String,
        acceptLanguage: String = HTTPClient.preferredAcceptLanguage()
    ) async -> MultiStreamReply {
        let body = try? JSONEncoder().encode(RosterPanicMuteRequest(muted: muted))
        let raw = await perform(
            path: "/api/screen/roster/panic-mute",
            ip: ip,
            port: port,
            method: "POST",
            body: body,
            deviceId: deviceId,
            hmacProof: hmacProof,
            acceptLanguage: acceptLanguage
        )
        return stampMultiStream(raw)
    }

    private func stampMultiStream(_ raw: RawReply) -> MultiStreamReply {
        let ok = (200 ... 299).contains(raw.status)
        let state = ok ? decode(ScreenStateResponse.self, from: raw) : nil
        let envelope = ok ? nil : decode(MultiStreamErrorEnvelope.self, from: raw)
        return MultiStreamReply(
            state: state,
            errorEnvelope: envelope,
            httpStatus: raw.status,
            reachable: raw.reachable
        )
    }
}
