// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.
//
// Lenient Codable response DTOs for protocol-6 `/api/screen` and `/api/screen/targets`.

import Foundation

public enum ScreenAppKind: Equatable, Hashable, Sendable {
    case desktop
    case steamBigPicture
    case playnite
    case unknown(String)

    public var wireName: String {
        switch self {
        case .desktop: "desktop"
        case .steamBigPicture: "steamBigPicture"
        case .playnite: "playnite"
        case let .unknown(raw): raw
        }
    }

    public init(wireName: String) {
        switch wireName {
        case "desktop": self = .desktop
        case "steamBigPicture": self = .steamBigPicture
        case "playnite": self = .playnite
        default: self = .unknown(wireName)
        }
    }
}

extension ScreenAppKind: Codable {
    public init(from decoder: Decoder) throws {
        let single = try decoder.singleValueContainer()
        let raw = (try? single.decode(String.self)) ?? ""
        self.init(wireName: raw)
    }

    public func encode(to encoder: Encoder) throws {
        var single = encoder.singleValueContainer()
        try single.encode(wireName)
    }
}

public enum ScreenCloseState: String, Codable, Equatable, Hashable, Sendable {
    case none
    case closing
    case stillRunning

    public init(wireName: String?) {
        switch wireName {
        case "closing": self = .closing
        case "stillRunning": self = .stillRunning
        default: self = .none
        }
    }
}

public struct ScreenApp: Codable, Equatable, Hashable, Sendable, Identifiable {
    public var id: String
    public var kind: ScreenAppKind
    public var name: String
    public var running: Bool
    public var closing: Bool
    public var closeState: ScreenCloseState

    public init(
        id: String,
        kind: ScreenAppKind,
        name: String,
        running: Bool = false,
        closing: Bool = false,
        closeState: ScreenCloseState? = nil
    ) {
        self.id = id
        self.kind = kind
        self.name = name
        self.running = running
        self.closing = closing
        self.closeState = closeState ?? (closing ? .closing : .none)
    }

    private enum CodingKeys: String, CodingKey {
        case id, kind, name, running, closing, closeState
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decodeIfPresent(String.self, forKey: .id) ?? ""
        kind = try container.decodeIfPresent(ScreenAppKind.self, forKey: .kind) ?? .unknown("")
        name = try container.decodeIfPresent(String.self, forKey: .name) ?? ""
        running = try container.decodeIfPresent(Bool.self, forKey: .running) ?? false
        closing = try container.decodeIfPresent(Bool.self, forKey: .closing) ?? false
        if let rawCloseState = try container.decodeIfPresent(String.self, forKey: .closeState) {
            closeState = ScreenCloseState(wireName: rawCloseState)
        } else {
            closeState = closing ? .closing : .none
        }
    }
}

public enum ScreenCurrentAppState: Equatable, Hashable, Sendable {
    case starting
    case running
    case unknown(String)

    public init(wireName: String) {
        switch wireName {
        case "starting": self = .starting
        case "running": self = .running
        default: self = .unknown(wireName)
        }
    }
}

public struct ScreenCurrentApp: Equatable, Hashable, Sendable {
    public var id: String
    public var state: ScreenCurrentAppState

    public init(id: String, state: ScreenCurrentAppState) {
        self.id = id
        self.state = state
    }
}

extension ScreenCurrentApp: Decodable {
    private enum CodingKeys: String, CodingKey { case id, state }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decodeIfPresent(String.self, forKey: .id) ?? ""
        let rawState = try container.decodeIfPresent(String.self, forKey: .state) ?? ""
        state = ScreenCurrentAppState(wireName: rawState)
    }
}

/// Who sent a Cast picture (`self` or `other`; absent defaults to `.other`).
public enum ScreenSentBy: Equatable, Hashable, Sendable {
    case selfDevice
    case other

    public init(wireName: String?) {
        self = wireName == "self" ? .selfDevice : .other
    }
}

/// Where the PC's picture is (`none`, `self`, `other`, `cast`).
/// Unknown wire values read as `.none` per contract.
public enum ScreenVideoPlace: Equatable, Hashable, Sendable {
    case none
    case selfDevice
    case other
    case cast(target: String, name: String, sentBy: ScreenSentBy)
}

extension ScreenVideoPlace: Decodable {
    private enum CodingKeys: String, CodingKey { case on, target, name, sentBy }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let place = try container.decodeIfPresent(String.self, forKey: .on) ?? "none"
        switch place {
        case "self":
            self = .selfDevice
        case "other":
            self = .other
        case "cast":
            let target = try container.decodeIfPresent(String.self, forKey: .target) ?? ""
            let name = try container.decodeIfPresent(String.self, forKey: .name) ?? ""
            let sentBy = try ScreenSentBy(wireName: container.decodeIfPresent(String.self, forKey: .sentBy))
            self = .cast(target: target, name: name, sentBy: sentBy)
        default:
            self = .none
        }
    }
}

public enum ScreenAudioPlace: Equatable, Hashable, Sendable {
    case none
    case selfDevice
    case other
    case cast

    public init(wireName: String?) {
        switch wireName {
        case "self": self = .selfDevice
        case "other": self = .other
        case "cast": self = .cast
        default: self = .none
        }
    }
}

public enum ScreenAudioRoute: Equatable, Hashable, Sendable {
    case picture
    case device
    /// Wire `"none"` (off while a picture shows). Named `.off` to avoid Swift `Optional.none` ambiguity.
    case off

    public init?(wireName: String?) {
        switch wireName {
        case "picture": self = .picture
        case "device": self = .device
        case "none": self = .off
        default: return nil
        }
    }
}

public struct ScreenAudioState: Equatable, Hashable, Sendable {
    public var on: ScreenAudioPlace
    /// Nil when absent or unknown on the wire.
    public var route: ScreenAudioRoute?

    public init(on: ScreenAudioPlace = .none, route: ScreenAudioRoute? = .picture) {
        self.on = on
        self.route = route
    }
}

extension ScreenAudioState: Decodable {
    private enum CodingKeys: String, CodingKey { case on, route }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        on = try ScreenAudioPlace(wireName: container.decodeIfPresent(String.self, forKey: .on))
        route = try ScreenAudioRoute(wireName: container.decodeIfPresent(String.self, forKey: .route))
    }
}

public enum ScreenVideoCodec: String, Codable, Equatable, Hashable, Sendable {
    case hevc
    case h264
}

public struct ScreenVideoStreamSpec: Equatable, Hashable, Sendable {
    public var codec: ScreenVideoCodec
    public var width: Int
    public var height: Int
    public var fps: Int
    public var hdr: ScreenDynamicRange?
    public var bitDepth: Int?
    public var colorSpace: ScreenColorSpace?
    public var displayMode: ScreenDisplayStrategy?
    public var virtualRefreshHz: Int?
    public var cursorChannel: Bool?

    public init(
        codec: ScreenVideoCodec,
        width: Int,
        height: Int,
        fps: Int,
        hdr: ScreenDynamicRange? = nil,
        bitDepth: Int? = nil,
        colorSpace: ScreenColorSpace? = nil,
        displayMode: ScreenDisplayStrategy? = nil,
        virtualRefreshHz: Int? = nil,
        cursorChannel: Bool? = nil
    ) {
        self.codec = codec
        self.width = width
        self.height = height
        self.fps = fps
        self.hdr = hdr
        self.bitDepth = bitDepth
        self.colorSpace = colorSpace
        self.displayMode = displayMode
        self.virtualRefreshHz = virtualRefreshHz
        self.cursorChannel = cursorChannel
    }

    public var isHdr10: Bool {
        hdr == .hdr10 || bitDepth == 10 || colorSpace == .bt2020pq
    }
}

extension ScreenVideoStreamSpec: Decodable {
    private enum CodingKeys: String, CodingKey {
        case codec, width, height, fps, hdr, bitDepth, colorSpace, displayMode, virtualRefreshHz, cursorChannel
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let rawCodec = try container.decode(String.self, forKey: .codec)
        guard let parsed = ScreenVideoCodec(rawValue: rawCodec) else {
            throw DecodingError.dataCorruptedError(forKey: .codec, in: container, debugDescription: "unknown codec")
        }
        codec = parsed
        width = try container.decodeIfPresent(Int.self, forKey: .width) ?? 0
        height = try container.decodeIfPresent(Int.self, forKey: .height) ?? 0
        fps = try container.decodeIfPresent(Int.self, forKey: .fps) ?? 0
        hdr = try container.decodeIfPresent(ScreenDynamicRange.self, forKey: .hdr)
        bitDepth = try container.decodeIfPresent(Int.self, forKey: .bitDepth)
        colorSpace = try container.decodeIfPresent(ScreenColorSpace.self, forKey: .colorSpace)
        displayMode = try container.decodeIfPresent(ScreenDisplayStrategy.self, forKey: .displayMode)
        virtualRefreshHz = try container.decodeIfPresent(Int.self, forKey: .virtualRefreshHz)
        cursorChannel = try container.decodeIfPresent(Bool.self, forKey: .cursorChannel)
    }
}

public struct ScreenAudioStreamSpec: Decodable, Equatable, Hashable, Sendable {
    public var codec: String
    public var channels: Int
    public var sampleRate: Int
    public var frameUs: Int
    public var soundStrategy: ScreenSoundStrategy?

    public init(
        codec: String = "opus",
        channels: Int = ScreenMediaConstants.audioChannels,
        sampleRate: Int = ScreenMediaConstants.audioSampleRate,
        frameUs: Int = ScreenMediaConstants.audioFrameUs,
        soundStrategy: ScreenSoundStrategy? = nil
    ) {
        self.codec = codec
        self.channels = channels
        self.sampleRate = sampleRate
        self.frameUs = frameUs
        self.soundStrategy = soundStrategy
    }

    private enum CodingKeys: String, CodingKey { case codec, channels, sampleRate, frameUs, soundStrategy }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        codec = try container.decodeIfPresent(String.self, forKey: .codec) ?? "opus"
        channels = try container.decodeIfPresent(Int.self, forKey: .channels) ?? ScreenMediaConstants.audioChannels
        sampleRate = try container.decodeIfPresent(Int.self, forKey: .sampleRate) ?? ScreenMediaConstants.audioSampleRate
        frameUs = try container.decodeIfPresent(Int.self, forKey: .frameUs) ?? ScreenMediaConstants.audioFrameUs
        soundStrategy = try container.decodeIfPresent(ScreenSoundStrategy.self, forKey: .soundStrategy)
    }
}

public enum ScreenCaptureStrategy: String, Codable, Equatable, Hashable, Sendable {
    case virtual
    case mirror

    public init?(wireName: String?) {
        switch wireName {
        case "virtual": self = .virtual
        case "mirror": self = .mirror
        default: return nil
        }
    }
}

public struct ScreenStreamOffer: Equatable, Hashable, Sendable {
    public var id: UInt32
    public var port: UInt16
    public var salt: String
    public var viewerTag: String
    public var aead: MediaAead
    public var video: ScreenVideoStreamSpec?
    public var audio: ScreenAudioStreamSpec?
    public var reportEveryFrames: Int
    public var maxFrameBytes: Int
    public var captureStrategy: ScreenCaptureStrategy?
    public var telemetry: ScreenStreamTelemetryDto?

    public init(
        id: UInt32,
        port: UInt16,
        salt: String,
        viewerTag: String,
        aead: MediaAead,
        video: ScreenVideoStreamSpec? = nil,
        audio: ScreenAudioStreamSpec? = nil,
        reportEveryFrames: Int = 1,
        maxFrameBytes: Int = ScreenMediaConstants.maxFrameBytes,
        captureStrategy: ScreenCaptureStrategy? = nil,
        telemetry: ScreenStreamTelemetryDto? = nil
    ) {
        self.id = id
        self.port = port
        self.salt = salt
        self.viewerTag = viewerTag
        self.aead = aead
        self.video = video
        self.audio = audio
        self.reportEveryFrames = reportEveryFrames
        self.maxFrameBytes = maxFrameBytes
        self.captureStrategy = captureStrategy
        self.telemetry = telemetry
    }
}

extension ScreenStreamOffer: Decodable {
    private enum CodingKeys: String, CodingKey {
        case id, port, salt, viewerTag, aead, video, audio, reportEveryFrames, maxFrameBytes, captureStrategy, telemetry
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UInt32.self, forKey: .id)
        let rawPort = try container.decodeIfPresent(Int.self, forKey: .port) ?? Int(ProtocolConstants.defaultScreenPort)
        port = UInt16(clamping: rawPort)
        salt = try container.decode(String.self, forKey: .salt)
        viewerTag = try container.decodeIfPresent(String.self, forKey: .viewerTag) ?? ""
        aead = try container.decode(MediaAead.self, forKey: .aead)
        video = try? container.decodeIfPresent(ScreenVideoStreamSpec.self, forKey: .video)
        audio = try? container.decodeIfPresent(ScreenAudioStreamSpec.self, forKey: .audio)
        reportEveryFrames = max(1, (try? container.decodeIfPresent(Int.self, forKey: .reportEveryFrames)) ?? 1)
        let maxBytes = (try? container.decodeIfPresent(Int.self, forKey: .maxFrameBytes))
            ?? ScreenMediaConstants.maxFrameBytes
        maxFrameBytes = min(max(maxBytes, 1), ScreenMediaConstants.maxFrameBytes)
        let rawStrategy = try? container.decodeIfPresent(String.self, forKey: .captureStrategy)
        captureStrategy = ScreenCaptureStrategy(wireName: rawStrategy)
        telemetry = try? container.decodeIfPresent(ScreenStreamTelemetryDto.self, forKey: .telemetry)
    }
}
