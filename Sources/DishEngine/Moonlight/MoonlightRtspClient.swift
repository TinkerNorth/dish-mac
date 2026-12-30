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

    private func exchange(_ request: MoonlightRtspRequest) async -> MoonlightRtspResponse? {
        let endpoint = NWEndpoint.hostPort(host: NWEndpoint.Host(address), port: NWEndpoint.Port(rawValue: port) ?? .any)
        let script = HostExchange<MoonlightRtspResponse?>.Script(
            request: Data(request.encode().utf8),
            maxBytes: Self.maxResponseBytes,
            read: { Self.reading($0, closed: $1) },
            noAnswer: nil,
            tooLong: nil
        )
        return await HostExchange.run(script, over: Outbound.hostConnection(to: endpoint, using: .tcp), budget: Self.timeout, on: queue)
    }

    /// The reply once its head is in and its body is complete: by the length
    /// the host named, or by the hang-up. A length over the cap is refused on the head alone.
    static func reading(_ received: Data, closed: Bool) -> HostExchange<MoonlightRtspResponse?>.Reading {
        guard let text = String(bytes: received, encoding: .utf8), let response = MoonlightRtspResponse.parse(text),
              received.range(of: Data("\r\n\r\n".utf8)) != nil || received.range(of: Data("\n\n".utf8)) != nil else { return .incomplete }
        let length = response.contentLength()
        if let length, length > maxResponseBytes {
            return .done(nil)
        }
        let bodyIsIn = length.map { response.payload.utf8.count >= $0 } ?? false
        return bodyIsIn || closed ? .done(response) : .incomplete
    }
}
