// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.
//
// The plaintext RTSP of the stream handshake (Wolf rtsp.adoc, parser.hpp),
// in the dialect real clients speak and hosts parse with a strict grammar:
// `<CMD> <target> RTSP/1.0`, CSeq, the client version, the session once the
// first SETUP named one, then the request's own options, a blank line, and
// the payload. Pure text; the engine writes it and reads the reply, one TCP
// connection per message because a host hangs up after each answer.

import Foundation

public struct MoonlightStreamConfig: Equatable, Sendable {
    public var width = 1280
    public var height = 720
    public var fps = 30
    public var refreshRateX100: Int?
    public var doubleRefresh = false
    public var codec: ScreenVideoCodec = .h264
    public var hdr10 = false
    public var chroma444 = false
    public var bitrateKbps = 500
    public var packetSize = 1024
    public var audioChannels = 2
    public var encryptionFlags: UInt32 = MoonlightEncryptionFlags.none
    public var refPicInvalidation = false
    public var virtualDisplay = false
    public var scaleFactor = 100

    public init() {}

    /// Builds a high-quality screen + sound stream config honoring D-98 / D-101 / D-103 settings.
    /// Preserves native aspect ratios (16:10, 5K, ultrawide), native refresh rates up to 240 Hz+,
    /// explicit HDR On/Auto/Off, 4:2:0 / 4:4:4 chroma, display strategy, and multi-channel audio.
    public static func forScreenStream(
        displayWidth: Int,
        displayHeight: Int,
        displayRefreshHz: Int,
        displaySupportsHdr10: Bool,
        supportsAv1Decode: Bool,
        serverInfo: MoonlightServerInfo?,
        quickSettings: StreamQuickSettings = StreamQuickSettings(),
        maxAudioChannels: Int = 2
    ) -> MoonlightStreamConfig {
        var cfg = MoonlightStreamConfig()
        let (width, height) = resolveResolution(
            preset: quickSettings.resolution,
            displayWidth: displayWidth,
            displayHeight: displayHeight
        )
        cfg.width = width
        cfg.height = height
        cfg.fps = resolveRefresh(preset: quickSettings.refresh, displayHz: displayRefreshHz)
        cfg.doubleRefresh = serverInfo?.vendor.supportsApolloExtensions == true
        cfg.refreshRateX100 = cfg.fps * (cfg.doubleRefresh ? 200 : 100)
        cfg.packetSize = 1392
        cfg.refPicInvalidation = true
        cfg.codec = resolveCodec(
            preference: quickSettings.codec,
            supportsAv1Decode: supportsAv1Decode,
            serverInfo: serverInfo
        )
        let hostSupportsHdr = serverInfo?.supportsHdr10 ?? false
        cfg.hdr10 = switch quickSettings.hdr {
        case .off: false
        case .on: cfg.codec != .h264
        case .auto: displaySupportsHdr10 && hostSupportsHdr && cfg.codec != .h264
        }
        cfg.chroma444 = switch quickSettings.color {
        case .yuv420: false
        case .yuv444: serverInfo?.supportsChroma444 ?? true
        }
        cfg.bitrateKbps = quickSettings.maxBitrateKbps > 0
            ? quickSettings.maxBitrateKbps
            : defaultBitrateKbps(width: width, height: height, fps: cfg.fps)
        cfg.audioChannels = resolveAudioChannels(
            preference: quickSettings.soundFormat,
            maxAudioChannels: maxAudioChannels
        )
        cfg.encryptionFlags = MoonlightEncryptionFlags.controlV2 | MoonlightEncryptionFlags.audio
        cfg.virtualDisplay = switch quickSettings.displayStrategy {
        case .auto: serverInfo?.supportsVirtualDisplay ?? false
        case .virtual: true
        case .physical: false
        }
        return cfg
    }

    private static func resolveResolution(
        preset: StreamResolutionPreset,
        displayWidth: Int,
        displayHeight: Int
    ) -> (Int, Int) {
        switch preset {
        case .r720p: return (1280, 720)
        case .r1080p: return (1920, 1080)
        case .r1440p: return (2560, 1440)
        case .r4k: return (3840, 2160)
        case .auto, .native:
            let safeW = max(640, displayWidth) & ~1
            let safeH = max(360, displayHeight) & ~1
            return (safeW, safeH)
        }
    }

    private static func resolveRefresh(preset: StreamRefreshPreset, displayHz: Int) -> Int {
        switch preset {
        case .auto: max(30, min(480, displayHz))
        case .hz30: 30
        case .hz60: 60
        case .hz90: 90
        case .hz120: 120
        case .hz144: 144
        case .hz165: 165
        case .hz240: 240
        }
    }

    private static func resolveAudioChannels(
        preference: StreamSoundFormatPreference,
        maxAudioChannels: Int
    ) -> Int {
        switch preference {
        case .surround71: return 8
        case .surround51: return 6
        case .stereo: return 2
        case .auto:
            if maxAudioChannels >= 8 {
                return 8
            }
            if maxAudioChannels >= 6 {
                return 6
            }
            return 2
        }
    }

    private static func resolveCodec(
        preference: StreamCodecPreference,
        supportsAv1Decode: Bool,
        serverInfo: MoonlightServerInfo?
    ) -> ScreenVideoCodec {
        let hostAv1 = serverInfo?.supportsAv1 ?? false
        let hostHevc = serverInfo?.supportsHevc ?? true
        switch preference {
        case .h264: return .h264
        case .hevc, .pyrowave: return hostHevc ? .hevc : .h264
        case .av1: return (supportsAv1Decode && hostAv1) ? .av1 : (hostHevc ? .hevc : .h264)
        case .auto:
            if supportsAv1Decode, hostAv1 {
                return .av1
            }
            if hostHevc {
                return .hevc
            }
            return .h264
        }
    }

    private static func defaultBitrateKbps(width: Int, height: Int, fps: Int) -> Int {
        let pixelsPerSec = Int64(width) * Int64(height) * Int64(fps)
        if pixelsPerSec >= Int64(3840) * 2160 * 144 {
            return 140_000
        }
        if pixelsPerSec >= Int64(3840) * 2160 * 100 {
            return 100_000
        }
        if pixelsPerSec >= Int64(3840) * 2160 * 50 {
            return 60000
        }
        if pixelsPerSec >= Int64(2560) * 1440 * 100 {
            return 50000
        }
        if pixelsPerSec >= Int64(2560) * 1440 * 50 {
            return 35000
        }
        if fps >= 100 {
            return 30000
        }
        return 20000
    }
}

public struct MoonlightRtspRequest: Equatable, Sendable {
    public var command: String
    public var target: String
    public var cseq: Int
    public var sessionId: String
    public var options: [(String, String)]
    public var payload: String

    public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.encode() == rhs.encode()
    }

    /// The wire text, CRLF throughout.
    public func encode() -> String {
        var out = "\(command) \(target) RTSP/1.0\r\n"
        out += "CSeq: \(cseq)\r\n"
        out += "X-GS-ClientVersion: \(MoonlightRtsp.clientVersion)\r\n"
        if !sessionId.isEmpty {
            out += "Session: \(sessionId)\r\n"
        }
        for (name, value) in options {
            out += "\(name): \(value)\r\n"
        }
        return out + "\r\n" + payload
    }
}

public enum MoonlightRtsp {
    /// What Moonlight 5.x clients advertise.
    public static let clientVersion = "14"
    public static let announceTarget = "streamid=control/13/0"

    public static func options(cseq: Int, target: String) -> MoonlightRtspRequest {
        MoonlightRtspRequest(command: "OPTIONS", target: target, cseq: cseq, sessionId: "", options: [], payload: "")
    }

    public static func describe(cseq: Int, target: String) -> MoonlightRtspRequest {
        MoonlightRtspRequest(
            command: "DESCRIBE",
            target: target,
            cseq: cseq,
            sessionId: "",
            options: [("Accept", "application/sdp")],
            payload: ""
        )
    }

    /// `streamId` is audio, video or control. The host assigns the real
    /// ports; the client-port hint rides along as it does for real clients.
    public static func setup(cseq: Int, streamId: String, sessionId: String) -> MoonlightRtspRequest {
        MoonlightRtspRequest(
            command: "SETUP",
            target: "streamid=\(streamId)/0/0",
            cseq: cseq,
            sessionId: sessionId,
            options: [
                ("Transport", "unicast;X-GS-ClientPort=50000-50001"),
                ("If-Modified-Since", "Thu, 01 Jan 1970 00:00:00 GMT")
            ],
            payload: ""
        )
    }

    public static func announce(cseq: Int, sessionId: String, sdp: String) -> MoonlightRtspRequest {
        MoonlightRtspRequest(
            command: "ANNOUNCE",
            target: announceTarget,
            cseq: cseq,
            sessionId: sessionId,
            options: [("Content-type", "application/sdp"), ("Content-length", String(sdp.utf8.count))],
            payload: sdp
        )
    }

    public static func play(cseq: Int, target: String, sessionId: String) -> MoonlightRtspRequest {
        MoonlightRtspRequest(command: "PLAY", target: target, cseq: cseq, sessionId: sessionId, options: [], payload: "")
    }

    /// The whole attribute set a real client sends, one per line. A host
    /// builds its stream configuration by looking each up by name and a miss
    /// is fatal: against a live Sunshine host the handful the dish itself
    /// cares about is answered 400, this set 200. Nothing here is decoration.
    public static func announceSdp(_ config: MoonlightStreamConfig) -> String {
        var lines = announceVideoSdpLines(config)
        lines.append(contentsOf: announceAudioAndGeneralSdpLines(config))
        if config.chroma444 {
            lines.append("a=x-ss-video[0].chromaSamplingType:1")
        }
        lines.append("t=0 0")
        return lines.map { $0 + "\r\n" }.joined()
    }

    private static func announceVideoSdpLines(_ config: MoonlightStreamConfig) -> [String] {
        let bitStreamFormat = switch config.codec {
        case .h264: 0
        case .hevc, .pyrowave: 1
        case .av1: 2
        }
        let cscMode = config.hdr10 ? 2 : 0
        let dynamicRange = config.hdr10 ? 1 : 0
        let rfi = config.refPicInvalidation ? 1 : 0
        let refreshX100 = config.refreshRateX100 ?? (config.fps * 100)
        return [
            "v=0",
            "o=android 0 14 IN IPv4 0.0.0.0",
            "s=NVIDIA Streaming Client",
            "a=x-nv-video[0].clientViewportWd:\(config.width)",
            "a=x-nv-video[0].clientViewportHt:\(config.height)",
            "a=x-nv-video[0].maxFPS:\(config.fps)",
            "a=x-nv-video[0].packetSize:\(config.packetSize)",
            "a=x-nv-video[0].rateControlMode:4",
            "a=x-nv-video[0].timeoutLengthMs:7000",
            "a=x-nv-video[0].framesWithInvalidRefThreshold:0",
            "a=x-nv-video[0].refPicInvalidation:\(rfi)",
            "a=x-nv-video[0].encoderCscMode:\(cscMode)",
            "a=x-nv-video[0].dynamicRangeMode:\(dynamicRange)",
            "a=x-nv-video[0].maxNumReferenceFrames:1",
            "a=x-nv-video[0].videoEncoderSlicesPerFrame:1",
            "a=x-nv-video[0].clientRefreshRateX100:\(refreshX100)",
            "a=x-nv-vqos[0].bitStreamFormat:\(bitStreamFormat)",
            "a=x-nv-vqos[0].bw.minimumBitrateKbps:\(config.bitrateKbps)",
            "a=x-nv-vqos[0].bw.maximumBitrateKbps:\(config.bitrateKbps)",
            "a=x-nv-vqos[0].fec.enable:1",
            "a=x-nv-vqos[0].fec.minRequiredFecPackets:2",
            "a=x-nv-vqos[0].fec.repairPercent:20",
            "a=x-nv-vqos[0].drc.enable:0",
            "a=x-nv-vqos[0].videoQualityScoreUpdateTime:5000",
            "a=x-nv-vqos[0].qosTrafficType:5"
        ]
    }

    private static func announceAudioAndGeneralSdpLines(_ config: MoonlightStreamConfig) -> [String] {
        let channelMask = MoonlightVendorDetector.channelMask(channels: config.audioChannels)
        let surroundEnable = config.audioChannels > 2 ? 1 : 0
        return [
            "a=x-nv-aqos.qosTrafficType:4",
            "a=x-nv-aqos.packetDuration:5",
            "a=x-nv-audio.surround.numChannels:\(config.audioChannels)",
            "a=x-nv-audio.surround.channelMask:\(channelMask)",
            "a=x-nv-audio.surround.enable:\(surroundEnable)",
            "a=x-nv-audio.surround.AudioQuality:\(surroundEnable)",
            "a=x-nv-general.useReliableUdp:13",
            "a=x-nv-general.featureFlags:167",
            "a=x-ml-general.featureFlags:3",
            "a=x-ss-general.encryptionEnabled:\(config.encryptionFlags)"
        ]
    }
}

/// A host's answer: the status line, the options in the order written, the
/// payload after the blank line. Hosts emit CRLF or bare LF; both parse.
public struct MoonlightRtspResponse: Equatable, Sendable {
    public var statusCode: Int
    public var statusMessage: String
    public var cseq: Int
    public var options: [String: String]
    public var payload: String

    public var ok: Bool {
        statusCode == 200
    }

    /// Nil when the first line is not an `RTSP/` status line, so a truncated
    /// or foreign reply is rejected rather than half-read.
    public static func parse(_ text: String) -> MoonlightRtspResponse? {
        let normalized = text.replacingOccurrences(of: "\r\n", with: "\n")
        let split = normalized.range(of: "\n\n")
        let head = split.map { String(normalized[..<$0.lowerBound]) } ?? normalized
        let payload = split.map { String(normalized[$0.upperBound...]) } ?? ""
        var lines = head.split(separator: "\n", omittingEmptySubsequences: true).map(String.init)
        guard !lines.isEmpty, let status = statusLine(lines.removeFirst()) else { return nil }
        var cseq = 0
        var options: [String: String] = [:]
        for line in lines {
            guard let colon = line.firstIndex(of: ":") else { continue }
            let name = line[..<colon].trimmingCharacters(in: .whitespaces)
            let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            if name.caseInsensitiveCompare("CSeq") == .orderedSame {
                cseq = Int(value) ?? cseq
            } else {
                options[name] = value
            }
        }
        return MoonlightRtspResponse(statusCode: status.code, statusMessage: status.message, cseq: cseq, options: options, payload: payload)
    }

    public func option(_ name: String) -> String? {
        options.first { $0.key.caseInsensitiveCompare(name) == .orderedSame }?.value
    }

    /// `server_port=<n>` of the Transport option: the port the stream answers on.
    public func serverPort() -> UInt16? {
        guard let transport = option("Transport"),
              let range = transport.range(of: "server_port=", options: .caseInsensitive) else { return nil }
        let digits = transport[range.upperBound...].prefix { $0.isNumber }
        guard let port = Int(digits), (1 ... 65535).contains(port) else { return nil }
        return UInt16(port)
    }

    /// The ENet connect token of the control SETUP, unsigned 32-bit: a live
    /// host's routinely sits above Int32.max (4270471497 came off a Sunshine),
    /// so it is read wide and narrowed, never parsed as a signed number.
    public func connectData() -> UInt32? {
        guard let text = option("X-SS-Connect-Data")?.trimmingCharacters(in: .whitespaces), !text.isEmpty,
              text.allSatisfy(\.isNumber), let wide = UInt64(text) else { return nil }
        return UInt32(truncatingIfNeeded: wide)
    }

    public func contentLength() -> Int? {
        option("Content-length").flatMap(Int.init).flatMap { $0 >= 0 ? $0 : nil }
    }

    /// The media ping payload, minted per session: unless it reaches the
    /// ports the SETUPs named, the host logs an initial ping timeout and ends
    /// the session seconds after PLAY.
    public func pingPayload() -> String? {
        option("X-SS-Ping-Payload").flatMap { $0.isEmpty ? nil : $0 }
    }

    /// The session the host assigned, without any `;timeout=` that follows it.
    public func sessionId() -> String? {
        guard let value = option("Session") else { return nil }
        let id = value.split(separator: ";", maxSplits: 1).first.map { $0.trimmingCharacters(in: .whitespaces) } ?? ""
        return id.isEmpty ? nil : id
    }

    private static func statusLine(_ line: String) -> (code: Int, message: String)? {
        let parts = line.trimmingCharacters(in: .whitespaces).split(separator: " ", maxSplits: 2, omittingEmptySubsequences: true)
        guard parts.count >= 2, parts[0].hasPrefix("RTSP/"), let code = Int(parts[1]) else { return nil }
        return (code, parts.count > 2 ? String(parts[2]) : "")
    }
}
