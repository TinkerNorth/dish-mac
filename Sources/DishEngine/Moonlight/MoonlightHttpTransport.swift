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
        let exchange = MoonlightHttpExchange(request: request, tls: tls, timeout: timeout, queue: queue)
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                exchange.start { continuation.resume(returning: $0) }
            }
        } onCancel: {
            exchange.cancel()
        }
    }
}

/// One request over one connection, finished exactly once: by the reply, the
/// close, the deadline, cancellation or a failure.
private final class MoonlightHttpExchange: Sendable {
    private typealias Callback = @Sendable (MoonlightHttpReply) -> Void
    private typealias Settled = (callback: Callback?, timer: (any DispatchSourceTimer)?)

    private struct Progress: Sendable {
        var finish: Callback?
        var deadlineTimer: (any DispatchSourceTimer)?
        var finished = false
        var buffer = Data()
        var head: MoonlightHttpFraming.Head?
    }

    private let request: MoonlightHttpRequest
    private let timeout: TimeInterval
    private let queue: DispatchQueue
    private let connection: NWConnection
    private let progress = TrackedLock(Progress(), "moonlight.httpExchange")

    init(
        request: MoonlightHttpRequest,
        tls: MoonlightTls?,
        timeout: TimeInterval,
        queue: DispatchQueue
    ) {
        self.request = request
        self.timeout = timeout
        self.queue = queue
        let tcp = NWProtocolTCP.Options()
        tcp.connectionTimeout = Int(timeout.rounded(.up))
        let parameters = tls.map { NWParameters(tls: Self.tlsOptions($0, queue: queue), tcp: tcp) } ?? NWParameters(tls: nil, tcp: tcp)
        connection = NWConnection(
            host: NWEndpoint.Host(request.host),
            port: NWEndpoint.Port(rawValue: request.port) ?? .http,
            using: parameters
        )
    }

    deinit {
        progress.withLock { $0.deadlineTimer?.cancel() }
    }

    func start(_ finish: @escaping Callback) {
        let alreadyFinished = progress.withLock { state -> Bool in
            if state.finished {
                return true
            }
            state.finish = finish
            state.deadlineTimer = makeOneShotTimer(deadline: .now() + timeout, on: queue) { [weak self] in self?.complete(.unreachable) }
            return false
        }
        if alreadyFinished {
            finish(.unreachable)
            return
        }
        connection.stateUpdateHandler = { [weak self] state in self?.stateChanged(state) }
        connection.start(queue: queue)
    }

    func cancel() {
        complete(.unreachable)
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

    private func stateChanged(_ state: NWConnection.State) {
        switch state {
        case .ready:
            connection.send(content: MoonlightHttpFraming.requestHead(request), completion: .contentProcessed { [weak self] error in
                if error != nil {
                    self?.complete(.unreachable)
                }
            })
            receive()
        case .failed, .cancelled, .waiting:
            // Waiting is where a refused or unroutable connect parks until the
            // network changes; for a host the user named, that is the failure.
            complete(.unreachable)
        case .setup, .preparing:
            break
        @unknown default:
            break
        }
    }

    private func receive() {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { [weak self] data, _, isComplete, error in
            guard let self else { return }
            let outcome = progress.withLock { state -> MoonlightHttpReply? in
                if let data {
                    if state.buffer.count + data.count > MoonlightHttpFraming.maxTotalBufferBytes {
                        return .payloadTooLarge
                    }
                    state.buffer.append(data)
                }
                if error != nil {
                    return .unreachable
                }
                if let reply = Self.reply(from: &state, closed: isComplete) {
                    return reply
                }
                return isComplete ? .unreachable : nil
            }
            if let outcome {
                complete(outcome)
                return
            }
            receive()
        }
    }

    /// The reply once the head is in and the body is framed complete; nil while more may come.
    private static func reply(from state: inout Progress, closed: Bool) -> MoonlightHttpReply? {
        if state.head == nil {
            guard let parsed = MoonlightHttpFraming.parseHead(state.buffer) else {
                return MoonlightHttpFraming.headOverflowed(state.buffer) ? .payloadTooLarge : nil
            }
            state.head = parsed
        }
        guard let head = state.head else { return nil }
        let framing = MoonlightHttpFraming.framing(head)
        switch MoonlightHttpFraming.bodyResult(framing, from: state.buffer.dropFirst(head.bodyStart), closed: closed) {
        case .incomplete:
            return nil
        case let .complete(body):
            return MoonlightHttpReply(status: head.status, rawBody: body, headers: head.headers)
        case .failed(.payloadTooLarge):
            return .payloadTooLarge
        case .failed(.malformed):
            return .malformed
        }
    }

    private func complete(_ reply: MoonlightHttpReply) {
        let settled = progress.withLock { state -> Settled? in
            guard !state.finished else { return nil }
            state.finished = true
            let result = (state.finish, state.deadlineTimer)
            state.finish = nil
            state.deadlineTimer = nil
            return result
        }
        guard let settled else { return }
        settled.timer?.cancel()
        connection.stateUpdateHandler = nil
        connection.cancel()
        settled.callback?(reply)
    }
}
