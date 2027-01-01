// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.
//
// One HTTP/1.1 GET over one connection, plain for the pairing phases the
// protocol fixes on the plaintext port, mutual TLS for everything after. A
// connection this opens is one it closes, and TLS session resumption is
// off: a resumed session carries the peer identity forward instead of
// presenting the client certificate again, so the host's verify callback
// never runs and Sunshine answers with a fatal internal_error alert. Never
// throws: every transport, handshake and pin failure is `unreachable`.

import DishCore
import Foundation
import Network
import Security

struct MoonlightHttpReply: Equatable, Sendable {
    var status: Int
    /// Raw binary response bytes (preserves PNG/JPEG/WebP `/appasset` payloads without UTF-8 corruption).
    var rawBody: Data
    /// Lowercased response headers (e.g., `etag`, `content-type`).
    var headers: [String: String]
    /// Non-nil when the response was rejected due to framing or payload size limits.
    var framingError: MoonlightHttpFraming.FramingError?

    var body: String {
        String(bytes: rawBody, encoding: .utf8) ?? ""
    }

    var etag: String? {
        headers["etag"]
    }

    init(
        status: Int,
        body: String,
        headers: [String: String] = [:],
        framingError: MoonlightHttpFraming.FramingError? = nil
    ) {
        self.status = status
        rawBody = Data(body.utf8)
        self.headers = headers
        self.framingError = framingError
    }

    init(
        status: Int,
        rawBody: Data,
        headers: [String: String] = [:],
        framingError: MoonlightHttpFraming.FramingError? = nil
    ) {
        self.status = status
        self.rawBody = rawBody
        self.headers = headers
        self.framingError = framingError
    }

    static let unreachable = MoonlightHttpReply(status: 0, rawBody: Data())
    static let payloadTooLarge = MoonlightHttpReply(status: 0, rawBody: Data(), framingError: .payloadTooLarge)
    static let malformed = MoonlightHttpReply(status: 0, rawBody: Data(), framingError: .malformed)

    var unreachable: Bool {
        status == 0
    }

    var ok: Bool {
        (200 ... 299).contains(status)
    }

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.status == rhs.status && lhs.rawBody == rhs.rawBody && lhs.framingError == rhs.framingError
    }
}

/// What a TLS exchange presents and whom it trusts: the leaf certificate's
/// DER is judged by `verifyLeaf` inside the handshake, so a refused host
/// never sees a request.
struct MoonlightTls {
    var identity: SecIdentity?
    var verifyLeaf: @Sendable (Data) -> Bool
}

final class MoonlightHttpTransport: Sendable {
    static let plainTimeout: TimeInterval = 5
    /// Wider than the plain half: every call pays for its own handshake.
    static let tlsTimeout: TimeInterval = 10
    /// Pairing phase 1: the host answers only once a human has typed the
    /// PIN into its own page. This is the human's window, not the network's.
    static let pinTimeout: TimeInterval = 120

    private let queue = DispatchQueue(label: "dish.moonlight.http", qos: .userInitiated)

    func get(_ request: MoonlightHttpRequest, tls: MoonlightTls?, timeout: TimeInterval) async -> MoonlightHttpReply {
        let endpoint = NWEndpoint.hostPort(host: NWEndpoint.Host(request.host), port: NWEndpoint.Port(rawValue: request.port) ?? .http)
        let parameters = tls.map { NWParameters(tls: Self.tlsOptions($0, queue: queue)) } ?? .tcp
        let script = HostExchange<MoonlightHttpReply>.Script(
            request: MoonlightHttpFraming.requestHead(request),
            maxBytes: MoonlightHttpFraming.maxTotalBufferBytes,
            read: { MoonlightHttpFraming.reading($0, closed: $1) },
            noAnswer: .unreachable,
            tooLong: .payloadTooLarge
        )
        return await HostExchange.run(script, over: Outbound.hostConnection(to: endpoint, using: parameters), budget: timeout, on: queue)
    }

    /// No resumption, the client identity when there is one, and the leaf
    /// judged by the caller inside the handshake.
    private static func tlsOptions(_ tls: MoonlightTls, queue: DispatchQueue) -> NWProtocolTLS.Options {
        let options = NWProtocolTLS.Options()
        let security = options.securityProtocolOptions
        sec_protocol_options_set_tls_resumption_enabled(security, false)
        sec_protocol_options_set_min_tls_protocol_version(security, .TLSv12)
        if let identity = tls.identity, let object = sec_identity_create(identity) {
            sec_protocol_options_set_local_identity(security, object)
        }
        let verify = tls.verifyLeaf
        let verifyBlock: sec_protocol_verify_t = { _, trust, complete in
            let secTrust = sec_trust_copy_ref(trust).takeRetainedValue()
            guard let chain = SecTrustCopyCertificateChain(secTrust) as? [SecCertificate], let leaf = chain.first else {
                complete(false)
                return
            }
            complete(verify(SecCertificateCopyData(leaf) as Data))
        }
        sec_protocol_options_set_verify_block(security, verifyBlock, queue)
        return options
    }
}
