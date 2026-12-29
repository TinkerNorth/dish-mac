// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Foundation

/// Narrow injectable async HTTP transport seam unlocking `< 5 ms` direct unit tests
/// over all Satellite REST clients without sockets or TLS handshakes.
package protocol HTTPTransport: Sendable {
    func data(for request: URLRequest) async throws -> (Data, URLResponse)
}

/// Production TOFU-pinned `URLSession` transport (genuinely `Sendable`, zero `@unchecked Sendable`).
package final class URLSessionHTTPTransport: HTTPTransport, Sendable {

    private let session: URLSession

    init(pinVerifier: @escaping PinVerifier) {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 5
        cfg.timeoutIntervalForResource = 5
        cfg.waitsForConnectivity = false
        session = URLSession(
            configuration: cfg,
            delegate: TofuPinningDelegate(verifier: pinVerifier),
            delegateQueue: nil
        )
    }

    deinit {
        // URLSession retains its delegate until invalidated.
        session.finishTasksAndInvalidate()
    }

    package func data(for request: URLRequest) async throws -> (Data, URLResponse) {
        try await session.data(for: request)
    }
}

/// One exchange's raw HTTP result before route-specific DTO decoding.
package struct SatelliteRawReply: Sendable {
    package var status = 0
    package var body = Data()
    package var etag: String?
    package var timedOut = false

    package var reachable: Bool {
        status != 0 || !body.isEmpty
    }

    package init(status: Int = 0, body: Data = Data(), etag: String? = nil, timedOut: Bool = false) {
        self.status = status
        self.body = body
        self.etag = etag
        self.timedOut = timedOut
    }
}

/// Shared request builder & JSON decoder backing the 3 domain Satellite REST clients.
package final class SatelliteHTTPExecutor: Sendable {

    private let transport: any HTTPTransport

    package init(transport: any HTTPTransport) {
        self.transport = transport
    }

    package func perform(
        path: String,
        ip: String,
        port: Int,
        method: String,
        body: Data? = nil,
        deviceId: String = "",
        hmacProof: String = "",
        timeout: TimeInterval? = nil,
        acceptLanguage: String? = nil,
        ifNoneMatch: String? = nil
    ) async -> SatelliteRawReply {
        guard !ip.isEmpty, var comps = URLComponents(string: path) else { return SatelliteRawReply() }
        comps.scheme = "https"
        comps.host = ip.hasPrefix("[") && ip.hasSuffix("]") ? String(ip.dropFirst().dropLast()) : ip
        comps.port = port
        guard let url = comps.url else { return SatelliteRawReply() }
        var req = URLRequest(url: url)
        if let timeout {
            req.timeoutInterval = timeout
        }
        req.httpMethod = method
        if body != nil {
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        if let acceptLanguage, !acceptLanguage.isEmpty {
            req.setValue(acceptLanguage, forHTTPHeaderField: "Accept-Language")
        }
        if let ifNoneMatch, !ifNoneMatch.isEmpty {
            req.setValue(ifNoneMatch, forHTTPHeaderField: "If-None-Match")
        }
        if !deviceId.isEmpty {
            req.setValue(deviceId, forHTTPHeaderField: "X-Device-Id")
        }
        if !hmacProof.isEmpty {
            req.setValue(hmacProof, forHTTPHeaderField: "X-Hmac-Proof")
        }
        req.httpBody = body
        do {
            let (data, response) = try await transport.data(for: req)
            let httpResponse = response as? HTTPURLResponse
            let etag = httpResponse?.value(forHTTPHeaderField: "ETag")
            return SatelliteRawReply(status: httpResponse?.statusCode ?? 0, body: data, etag: etag)
        } catch {
            return SatelliteRawReply(timedOut: (error as? URLError)?.code == .timedOut)
        }
    }

    /// Lenient decode: an unreachable reply or an unparseable body yields `nil`.
    package func decode<T: Decodable>(_ type: T.Type, from raw: SatelliteRawReply) -> T? {
        guard raw.reachable, !raw.body.isEmpty else { return nil }
        return try? JSONDecoder().decode(type, from: raw.body)
    }

    package static func preferredAcceptLanguage() -> String {
        Locale.preferredLanguages.first ?? "en"
    }
}
