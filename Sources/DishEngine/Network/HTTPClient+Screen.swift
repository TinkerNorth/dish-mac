// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import CryptoKit
import DishCore
import Foundation

/// Authenticated artwork fetch result supporting `If-None-Match` / `304 Not Modified` (D-104).
package enum AppArtFetchResult: Equatable, Sendable {
    case image(Data, etag: String?)
    case notModified
    case unavailable
}

/// D-104 magic-byte & 4 MiB safety checks for authenticated LAN artwork payloads.
package enum AppArtValidation {
    package static let maxBytes = 4 * 1024 * 1024

    /// Deterministic 16-hex host prefix so `AppArtworkCache.evictHost(connectionId:)`
    /// can locate and delete every cached image for a forgotten PC cleanly in O(N).
    package static func hostHexPrefix(connectionId: String) -> String {
        let digest = SHA256.hash(data: Data("host:\(connectionId)".utf8))
        return digest.prefix(8).map { String(format: "%02x", locale: Locale(identifier: "en_US_POSIX"), $0) }.joined()
    }

    /// Deterministic traversal-safe 64-hex filename stem for `(connectionId, appId, variant)`:
    /// 16-hex host prefix + 48-hex item SHA-256 digest (64 lowercase hex digits total).
    package static func sha256DiskStem(connectionId: String, appId: String, variant: ScreenAppArtVariant) -> String {
        let hostPrefix = hostHexPrefix(connectionId: connectionId)
        let input = "\(connectionId)\u{0}\(appId)\u{0}\(variant.rawValue)"
        let digest = SHA256.hash(data: Data(input.utf8))
        let itemSuffix = digest.prefix(24).map { String(format: "%02x", locale: Locale(identifier: "en_US_POSIX"), $0) }.joined()
        return hostPrefix + itemSuffix
    }

    /// Verifies PNG (`89 50 4E 47`), JPEG (`FF D8 FF`), or WebP (`RIFF....WEBP`) magic bytes.
    package static func hasRecognizedImageMagic(_ data: Data) -> Bool {
        guard data.count >= 4 else { return false }
        let b0 = data[data.startIndex]
        let b1 = data[data.index(data.startIndex, offsetBy: 1)]
        let b2 = data[data.index(data.startIndex, offsetBy: 2)]
        let b3 = data[data.index(data.startIndex, offsetBy: 3)]
        if b0 == 0x89, b1 == 0x50, b2 == 0x4E, b3 == 0x47 {
            return true
        }
        if b0 == 0xFF, b1 == 0xD8, b2 == 0xFF {
            return true
        }
        if data.count >= 12,
           b0 == 0x52, b1 == 0x49, b2 == 0x46, b3 == 0x46,
           data[data.index(data.startIndex, offsetBy: 8)] == 0x57,
           data[data.index(data.startIndex, offsetBy: 9)] == 0x45,
           data[data.index(data.startIndex, offsetBy: 10)] == 0x42,
           data[data.index(data.startIndex, offsetBy: 11)] == 0x50
        {
            return true
        }
        return false
    }
}

/// Protocol-6 / 7 `/api/screen*` routes on `HTTPClient`.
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

    /// `GET /api/screen/library` — full catalog (Desktop, Steam, Playnite, Epic, GOG, custom) for `All apps` (Protocol 7 / D-104).
    func getScreenLibrary(
        ip: String,
        port: Int,
        deviceId: String,
        hmacProof: String,
        acceptLanguage: String = HTTPClient.preferredAcceptLanguage(),
        ifNoneMatch: String? = nil
    ) async -> (response: ScreenLibraryResponse?, etag: String?, notModified: Bool) {
        let raw = await perform(
            path: "/api/screen/library",
            ip: ip,
            port: port,
            method: "GET",
            body: nil,
            deviceId: deviceId,
            hmacProof: hmacProof,
            acceptLanguage: acceptLanguage,
            ifNoneMatch: ifNoneMatch
        )
        if raw.status == 304 {
            return (nil, raw.etag ?? ifNoneMatch, true)
        }
        guard raw.status == 200 else { return (nil, nil, false) }
        return (decode(ScreenLibraryResponse.self, from: raw), raw.etag, false)
    }

    /// `GET /api/screen/apps/{id}/art?variant=cover|hero|logo|icon` — offline box art with `If-None-Match` (D-104).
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
        let raw = await perform(
            path: "/api/screen/apps/\(encodedId)/art?variant=\(variant.rawValue)",
            ip: ip,
            port: port,
            method: "GET",
            body: nil,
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

    /// `POST /api/screen/overlay` — controls the Chromecast receiver telemetry HUD (`off`, `intro`, `pinned`, D-109).
    func postScreenOverlay(
        ip: String,
        port: Int,
        mode: ScreenCastOverlayMode,
        deviceId: String,
        hmacProof: String
    ) async -> Bool {
        let body = try? JSONEncoder().encode(ScreenOverlayRequest(overlay: mode))
        let raw = await perform(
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

    /// `POST /api/host/sleep` — suspend the PC when `power.sleepAllowed == true` (Protocol 7 / D-101).
    func postHostSleep(
        ip: String,
        port: Int,
        deviceId: String,
        hmacProof: String
    ) async -> Bool {
        let raw = await perform(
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

    /// Lightweight unauthenticated host probe (`GET /api/host` with fallback to `/api/server/capabilities`)
    /// used by D-98 `< 800 ms` parallel custom-connection auto-probing.
    func probeHostReachable(ip: String, port: Int) async -> Bool {
        let hostRaw = await perform(
            path: "/api/host",
            ip: ip,
            port: port,
            method: "GET",
            body: nil,
            deviceId: "",
            hmacProof: ""
        )
        if hostRaw.reachable, hostRaw.status != 404 {
            return true
        }
        let capRaw = await perform(
            path: "/api/server/capabilities",
            ip: ip,
            port: port,
            method: "GET",
            body: nil,
            deviceId: "",
            hmacProof: ""
        )
        return capRaw.reachable && (200 ... 299).contains(capRaw.status)
    }

    static func preferredAcceptLanguage() -> String {
        Locale.preferredLanguages.first ?? "en"
    }

    func stampScreenState(_ raw: RawReply) -> ScreenStateReply {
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
