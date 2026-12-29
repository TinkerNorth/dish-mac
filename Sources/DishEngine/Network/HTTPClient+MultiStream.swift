// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import Foundation

/// Stamped compact reply from Protocol 8 `/api/screen/streams*` & `/roster/panic-mute`
/// endpoints, matching live `satellite/src/net/routes_client.cpp` (`201`/`200` compact
/// JSON + structured v8 error envelope on 4xx/5xx).
struct MultiStreamReply: Equatable, Sendable {
    var ok = false
    /// Protocol 8 fast-path tier (`1|2|3`; `ERR-WIRE-05`).
    var fastPath: Int?
    var stream: MultiStreamEntryDto?
    var streamId: UInt32?
    var port: UInt16?
    var salt: String?
    var viewerTag: String?
    var aead: MediaAead?
    var reportEveryFrames: Int?
    var maxFrameBytes: Int?
    var audioChannels: Int?
    var capturedChannels: Int?
    var displayId: String?
    var inputPolicy: StreamInputControlMode?
    var panicMutedGuests: Bool?
    var compactReply: MultiStreamCompactReplyDto?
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

    /// Builds a direct `ScreenStreamOffer` from a `POST /api/screen/streams` HTTP 201 reply
    /// so Dish opens UDP immediately without waiting for `GET /api/screen` (`MS-MAC-01`).
    func makeStreamOffer() -> ScreenStreamOffer? {
        compactReply?.makeStreamOffer()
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

/// Stamped reply from Protocol 8 `GET /api/screen/streams` (`ERR-WIRE-09`).
struct MultiStreamStreamsReply: Equatable, Sendable {
    var response: MultiStreamStreamsResponse?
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

    /// `GET /api/screen/streams` — canonical Protocol 8 active-stream roster (`ERR-WIRE-09`).
    func getScreenStreams(
        ip: String,
        port: Int,
        deviceId: String,
        hmacProof: String,
        acceptLanguage: String = HTTPClient.preferredAcceptLanguage()
    ) async -> MultiStreamStreamsReply {
        let raw = await perform(
            path: "/api/screen/streams",
            ip: ip,
            port: port,
            method: "GET",
            body: nil,
            deviceId: deviceId,
            hmacProof: hmacProof,
            acceptLanguage: acceptLanguage
        )
        let errorBody = decode(RestErrorBody.self, from: raw)
        let decoded = raw.status == 200 ? decode(MultiStreamStreamsResponse.self, from: raw) : nil
        return MultiStreamStreamsReply(
            response: decoded,
            error: nonEmpty(errorBody?.error),
            code: nonEmpty(errorBody?.code),
            httpStatus: raw.status,
            reachable: raw.reachable
        )
    }

    /// `DELETE /api/screen/streams/:id?stopApp=...` — leave own stream or (Admin) remove a sibling viewer (`ERR-WIRE-12`).
    func deleteScreenStream(
        ip: String,
        port: Int,
        streamId: UInt32,
        stopApp: Bool = false,
        deviceId: String,
        hmacProof: String,
        acceptLanguage: String = HTTPClient.preferredAcceptLanguage()
    ) async -> MultiStreamReply {
        let query = stopApp ? "true" : "false"
        let raw = await perform(
            path: "/api/screen/streams/\(streamId)?stopApp=\(query)",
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

    /// `POST /api/screen/streams/:id/input-policy` — Admin update of a viewer's input policy.
    func postStreamInputPolicy(
        ip: String,
        port: Int,
        streamId: UInt32,
        mode: StreamInputControlMode,
        deviceId: String,
        hmacProof: String,
        acceptLanguage: String = HTTPClient.preferredAcceptLanguage()
    ) async -> MultiStreamReply {
        let body = try? JSONEncoder().encode(StreamInputPolicyRequest(inputPolicy: mode))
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
        let is2xx = (200 ... 299).contains(raw.status)
        if is2xx, !raw.body.isEmpty {
            guard let compact = decode(MultiStreamCompactReplyDto.self, from: raw) else {
                // ERR-WIRE-05: never swallow a malformed 2xx JSON body as `ok = true`.
                return MultiStreamReply(
                    ok: false,
                    errorEnvelope: MultiStreamErrorEnvelope(
                        ok: false,
                        error: "Malformed JSON response",
                        code: "DECODE_ERROR"
                    ),
                    httpStatus: raw.status,
                    reachable: raw.reachable
                )
            }
            return MultiStreamReply(
                ok: compact.ok,
                fastPath: compact.fastPath,
                stream: compact.stream,
                streamId: compact.streamId ?? compact.stream?.id,
                port: compact.port,
                salt: compact.salt,
                viewerTag: compact.viewerTag,
                aead: compact.aead,
                reportEveryFrames: compact.reportEveryFrames,
                maxFrameBytes: compact.maxFrameBytes,
                audioChannels: compact.audioChannels,
                capturedChannels: compact.capturedChannels,
                displayId: compact.displayId ?? compact.stream?.displayId,
                inputPolicy: compact.inputPolicy ?? compact.stream?.inputMode,
                panicMutedGuests: compact.panicMutedGuests,
                compactReply: compact,
                errorEnvelope: nil,
                httpStatus: raw.status,
                reachable: raw.reachable
            )
        }
        let envelope = is2xx ? nil : decode(MultiStreamErrorEnvelope.self, from: raw)
        return MultiStreamReply(
            ok: is2xx,
            errorEnvelope: envelope,
            httpStatus: raw.status,
            reachable: raw.reachable
        )
    }
}
