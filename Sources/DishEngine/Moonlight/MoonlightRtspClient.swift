// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.
//
// The plaintext RTSP handshake over TCP, one connection per message because
// a Moonlight host answers exactly one message per connection and hangs up:
// an idle read straight after the OPTIONS reply returns end of stream, and a
// second message written into that socket is never seen at all. The reply
// is framed by that hang-up as much as by Content-length; the DESCRIBE SDP
// arrives with no length at all. Message text is the pure MoonlightRtsp codec;
// this owns the sockets, the CSeq and the session the host assigned.

import DishCore
import Foundation
import Network

/// What the handshake negotiated: the control port the ENet link dials with
/// the connect token, the media ports the pings keep open (a host may name
/// none for one), and the per-session ping payload.
struct MoonlightStreamPorts: Equatable {
    var controlPort: UInt16
    var videoPort: UInt16?
    var audioPort: UInt16?
    var connectData: UInt32
    var pingPayload: String
}

final class MoonlightRtspClient: @unchecked Sendable {
    static let timeout: TimeInterval = 5
    /// Hard 64 KiB cap on any single RTSP response (headers + SDP) so a rogue host cannot OOM the client.
    static let maxResponseBytes = 64 * 1024

    private let address: String
    private let port: UInt16
    private let queue: DispatchQueue
    private var cseq = 0
    private var sessionId = ""
    private var ports = MoonlightStreamPorts(controlPort: 0, videoPort: nil, audioPort: nil, connectData: 0, pingPayload: "")

    init(address: String, port: UInt16, queue: DispatchQueue = DispatchQueue(label: "dish.moonlight.rtsp")) {
        self.address = address
        self.port = port
        self.queue = queue
    }

    var target: String {
        "rtsp://\(CustomConnectionAddressParser.uriHost(address)):\(port)"
    }

    /// The whole handshake in the steps' order; nil at the first step the host
    /// refuses or drops.
    func handshake(config: MoonlightStreamConfig = MoonlightStreamConfig()) async -> MoonlightStreamPorts? {
        for step in MoonlightRtspStep.allCases {
            guard await perform(step, config: config) else { return nil }
        }
        return negotiated
    }

    /// Once every step has passed: the control port is required, the media ports are not.
    var negotiated: MoonlightStreamPorts? {
        ports.controlPort == 0 ? nil : ports
    }

    /// One step, as the session reducer asks for it: true on a 200.
    func perform(_ step: MoonlightRtspStep, config: MoonlightStreamConfig = MoonlightStreamConfig()) async -> Bool {
        cseq += 1
        guard let response = await exchange(request(for: step, cseq: cseq, config: config)), response.ok else { return false }
        absorb(step, response)
        return true
    }

    private func request(for step: MoonlightRtspStep, cseq: Int, config: MoonlightStreamConfig) -> MoonlightRtspRequest {
        switch step {
        case .options: MoonlightRtsp.options(cseq: cseq, target: target)
        case .describe: MoonlightRtsp.describe(cseq: cseq, target: target)
        case .setupAudio: MoonlightRtsp.setup(cseq: cseq, streamId: "audio", sessionId: sessionId)
        case .setupVideo: MoonlightRtsp.setup(cseq: cseq, streamId: "video", sessionId: sessionId)
        case .setupControl: MoonlightRtsp.setup(cseq: cseq, streamId: "control", sessionId: sessionId)
        case .announce: MoonlightRtsp.announce(cseq: cseq, sessionId: sessionId, sdp: MoonlightRtsp.announceSdp(config))
        case .play: MoonlightRtsp.play(cseq: cseq, target: target, sessionId: sessionId)
        }
    }

    /// The facts each SETUP leaves behind: the session the first one named,
    /// the ports, the connect token, the ping payload.
    private func absorb(_ step: MoonlightRtspStep, _ response: MoonlightRtspResponse) {
        if sessionId.isEmpty, let named = response.sessionId() {
            sessionId = named
        }
        switch step {
        case .setupAudio:
            ports.audioPort = response.serverPort()
            if ports.pingPayload.isEmpty, let payload = response.pingPayload() {
                ports.pingPayload = payload
            }
        case .setupVideo:
            ports.videoPort = response.serverPort()
            if ports.pingPayload.isEmpty, let payload = response.pingPayload() {
                ports.pingPayload = payload
            }
        case .setupControl:
            ports.controlPort = response.serverPort() ?? 0
            ports.connectData = response.connectData() ?? 0
        case .options, .describe, .announce, .play:
            break
        }
    }

    /// One request over one connection: connect, write, read until the host
    /// hangs up or Content-length is satisfied, parse.
    private func exchange(_ request: MoonlightRtspRequest) async -> MoonlightRtspResponse? {
        let exchange = MoonlightRtspExchange(
            host: address,
            port: port,
            text: request.encode(),
            timeout: Self.timeout,
            queue: queue
        )
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                exchange.start { continuation.resume(returning: $0) }
            }
        } onCancel: {
            exchange.cancel()
        }
    }
}

/// One message on one connection, finished exactly once.
private final class MoonlightRtspExchange: Sendable {
    private typealias Callback = @Sendable (MoonlightRtspResponse?) -> Void
    private typealias Settled = (callback: Callback?, timer: (any DispatchSourceTimer)?)

    private struct Progress: Sendable {
        var finish: Callback?
        var deadlineTimer: (any DispatchSourceTimer)?
        var finished = false
        var buffer = Data()
    }

    private let text: String
    private let timeout: TimeInterval
    private let queue: DispatchQueue
    private let connection: NWConnection
    private let progress = TrackedLock(Progress(), "moonlight.rtspExchange")

    init(
        host: String,
        port: UInt16,
        text: String,
        timeout: TimeInterval,
        queue: DispatchQueue
    ) {
        self.text = text
        self.timeout = timeout
        self.queue = queue
        let tcp = NWProtocolTCP.Options()
        tcp.connectionTimeout = Int(timeout.rounded(.up))
        connection = NWConnection(
            host: NWEndpoint.Host(host),
            port: NWEndpoint.Port(rawValue: port) ?? .any,
            using: NWParameters(tls: nil, tcp: tcp)
        )
    }

    deinit {
        progress.withLock { $0.deadlineTimer?.cancel() }
    }

    func start(_ finish: @escaping @Sendable (MoonlightRtspResponse?) -> Void) {
        let alreadyFinished = progress.withLock { state -> Bool in
            if state.finished {
                return true
            }
            state.finish = finish
            state.deadlineTimer = makeOneShotTimer(deadline: .now() + timeout, on: queue) { [weak self] in self?.complete(nil) }
            return false
        }
        if alreadyFinished {
            finish(nil)
            return
        }
        connection.stateUpdateHandler = { [weak self] state in self?.stateChanged(state) }
        connection.start(queue: queue)
    }

    func cancel() {
        complete(nil)
    }

    private func stateChanged(_ state: NWConnection.State) {
        switch state {
        case .ready:
            let processed = NWConnection.SendCompletion.contentProcessed { [weak self] error in
                if error != nil {
                    self?.complete(nil)
                }
            }
            connection.send(content: Data(text.utf8), completion: processed)
            receive()
        case .failed, .cancelled, .waiting:
            // Waiting is where a refused or unroutable connect parks until the
            // network changes; for a host the user named, that is the failure.
            complete(nil)
        case .setup, .preparing:
            break
        @unknown default:
            break
        }
    }

    private func receive() {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { [weak self] data, _, isComplete, error in
            guard let self else { return }
            let outcome = progress.withLock { state -> (overflow: Bool, response: MoonlightRtspResponse?) in
                if let data {
                    if state.buffer.count + data.count > MoonlightRtspClient.maxResponseBytes {
                        return (true, nil)
                    }
                    state.buffer.append(data)
                }
                if error != nil {
                    return (false, nil)
                }
                return (false, Self.framed(buffer: state.buffer, closed: isComplete))
            }
            if outcome.overflow || error != nil {
                complete(nil)
                return
            }
            if let response = outcome.response {
                complete(response)
                return
            }
            if isComplete {
                complete(nil)
                return
            }
            receive()
        }
    }

    /// The reply once its head is in and its body is complete: by the length
    /// the host named, or by the hang-up.
    private static func framed(buffer: Data, closed: Bool) -> MoonlightRtspResponse? {
        guard let text = String(bytes: buffer, encoding: .utf8), let response = MoonlightRtspResponse.parse(text),
              buffer.range(of: Data("\r\n\r\n".utf8)) != nil || buffer.range(of: Data("\n\n".utf8)) != nil else { return nil }
        if let length = response.contentLength() {
            if length > MoonlightRtspClient.maxResponseBytes {
                return nil
            }
            return response.payload.utf8.count >= length || closed ? response : nil
        }
        return closed ? response : nil
    }

    private func complete(_ response: MoonlightRtspResponse?) {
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
        settled.callback?(response)
    }
}
