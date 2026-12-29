// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.
//
// Protocol 8 Multi-Stream & Cast REST request/compact-reply DTOs aligned 1:1
// with live `satellite/src/net/screen_json.cpp` (`parseCreateStreamRequest`,
// `parsePatchStreamRequest`) and `satellite/src/net/routes_client.cpp`.

import Foundation

/// Flat `"displaySource"` object parsed by `parseCreateStreamRequest` & `parsePatchStreamRequest`.
public struct CreateStreamDisplaySource: Encodable, Equatable, Sendable {
    public var mode: String
    public var displayId: String?
    public var width: Int?
    public var height: Int?
    public var refreshHz: Int?
    public var hdr10: Bool?

    public init(
        mode: String,
        displayId: String? = nil,
        width: Int? = nil,
        height: Int? = nil,
        refreshHz: Int? = nil,
        hdr10: Bool? = nil
    ) {
        self.mode = mode
        self.displayId = displayId
        self.width = width
        self.height = height
        self.refreshHz = refreshHz
        self.hdr10 = hdr10
    }

    public static func attach(displayId: String) -> CreateStreamDisplaySource {
        CreateStreamDisplaySource(mode: "attach", displayId: displayId)
    }

    public static func none() -> CreateStreamDisplaySource {
        CreateStreamDisplaySource(mode: "none")
    }

    public static func auto() -> CreateStreamDisplaySource {
        CreateStreamDisplaySource(mode: "auto")
    }

    public static func createVirtual(
        width: Int,
        height: Int,
        refreshHz: Int,
        hdr10: Bool = false
    ) -> CreateStreamDisplaySource {
        CreateStreamDisplaySource(
            mode: "create_virtual",
            width: width,
            height: height,
            refreshHz: refreshHz,
            hdr10: hdr10
        )
    }
}

public struct CreateStreamAudioRequest: Encodable, Equatable, Sendable {
    public var route: MultiStreamAudioRoute
    public var source: MultiStreamAudioSource?
    public var soundStrategy: String?

    public init(
        route: MultiStreamAudioRoute = .withStream,
        source: MultiStreamAudioSource? = nil,
        soundStrategy: String? = nil
    ) {
        self.route = route
        self.source = source
        self.soundStrategy = soundStrategy
    }
}

/// Request body for `POST /api/screen/streams` (`parseCreateStreamRequest`).
public struct CreateStreamRequest: Encodable, Equatable, Sendable {
    public var app: String?
    public var displaySource: CreateStreamDisplaySource?
    public var inputPolicy: StreamInputControlMode?
    public var takeOver: Bool?
    public var target: String?
    public var audio: CreateStreamAudioRequest?
    public var viewer: ScreenViewerDescriptor?
    public var quickSettings: StreamQuickSettingsWire?

    public init(
        app: String? = nil,
        displaySource: CreateStreamDisplaySource? = nil,
        inputPolicy: StreamInputControlMode? = nil,
        takeOver: Bool? = nil,
        target: String? = nil,
        audio: CreateStreamAudioRequest? = nil,
        viewer: ScreenViewerDescriptor? = nil,
        quickSettings: StreamQuickSettingsWire? = nil
    ) {
        self.app = app
        self.displaySource = displaySource
        self.inputPolicy = inputPolicy
        self.takeOver = takeOver
        self.target = target
        self.audio = audio
        self.viewer = viewer
        self.quickSettings = quickSettings
    }
}

/// Request body for `PATCH /api/screen/streams/:id` (`parsePatchStreamRequest`).
public struct PatchStreamRequest: Encodable, Equatable, Sendable {
    public var displaySource: CreateStreamDisplaySource?
    public var audio: CreateStreamAudioRequest?
    public var sessionMode: String?
    public var quickSettings: StreamQuickSettingsWire?

    public init(
        displaySource: CreateStreamDisplaySource? = nil,
        audio: CreateStreamAudioRequest? = nil,
        sessionMode: String? = nil,
        quickSettings: StreamQuickSettingsWire? = nil
    ) {
        self.displaySource = displaySource
        self.audio = audio
        self.sessionMode = sessionMode
        self.quickSettings = quickSettings
    }
}

/// Request body for `POST /api/screen/streams/:id/input-policy` (`streamInputPolicyV8Route`).
public struct StreamInputPolicyRequest: Encodable, Equatable, Sendable {
    public var inputPolicy: StreamInputControlMode

    public init(inputPolicy: StreamInputControlMode) {
        self.inputPolicy = inputPolicy
    }
}

/// Request body for `POST /api/screen/roster/panic-mute` (`panicMuteV8Route`).
public struct RosterPanicMuteRequest: Encodable, Equatable, Sendable {
    public var muted: Bool

    public init(muted: Bool) {
        self.muted = muted
    }
}

/// Request body for `POST /api/screen/overlay` (`overlayScreenRoute`).
public struct ScreenOverlayRequest: Encodable, Equatable, Sendable {
    public var overlay: ScreenCastOverlayMode

    public init(overlay: ScreenCastOverlayMode) {
        self.overlay = overlay
    }
}

/// Compact 2xx response envelope returned by Satellite Protocol 8 mutation endpoints
/// (`POST /api/screen/streams` 201, `PATCH /api/screen/streams/:id` 200, `DELETE`, etc.).
/// Decodes all 13 canonical HTTP 201 media fields (`ERR-WIRE-05`) and `fastPath` integer `1|2|3`
/// with legacy `Bool` fallback (`true -> 1`, `false -> 0`).
public struct MultiStreamCompactReplyDto: Decodable, Equatable, Sendable {
    public var ok: Bool
    public var fastPath: Int?
    public var stream: MultiStreamEntryDto?
    public var streamId: UInt32?
    public var displayId: String?
    public var inputPolicy: StreamInputControlMode?
    public var panicMutedGuests: Bool?
    public var port: UInt16?
    public var salt: String?
    public var viewerTag: String?
    public var aead: MediaAead?
    public var reportEveryFrames: Int?
    public var maxFrameBytes: Int?
    public var audioChannels: Int?
    public var capturedChannels: Int?

    public init(
        ok: Bool = false,
        fastPath: Int? = nil,
        stream: MultiStreamEntryDto? = nil,
        streamId: UInt32? = nil,
        displayId: String? = nil,
        inputPolicy: StreamInputControlMode? = nil,
        panicMutedGuests: Bool? = nil,
        port: UInt16? = nil,
        salt: String? = nil,
        viewerTag: String? = nil,
        aead: MediaAead? = nil,
        reportEveryFrames: Int? = nil,
        maxFrameBytes: Int? = nil,
        audioChannels: Int? = nil,
        capturedChannels: Int? = nil
    ) {
        (self.ok, self.fastPath, self.stream, self.streamId) = (ok, fastPath, stream, streamId)
        (self.displayId, self.inputPolicy, self.panicMutedGuests) = (displayId, inputPolicy, panicMutedGuests)
        (self.port, self.salt, self.viewerTag, self.aead) = (port, salt, viewerTag, aead)
        (self.reportEveryFrames, self.maxFrameBytes) = (reportEveryFrames, maxFrameBytes)
        (self.audioChannels, self.capturedChannels) = (audioChannels, capturedChannels)
    }

    private enum CodingKeys: String, CodingKey {
        case ok, fastPath, stream, streamId, displayId, inputPolicy, panicMutedGuests
        case port, salt, viewerTag, aead, reportEveryFrames, maxFrameBytes, audioChannels, capturedChannels
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        ok = try container.decodeIfPresent(Bool.self, forKey: .ok) ?? false
        fastPath = Self.decodeFastPath(from: container)
        stream = try? container.decodeIfPresent(MultiStreamEntryDto.self, forKey: .stream)
        streamId = try container.decodeIfPresent(UInt32.self, forKey: .streamId)
        displayId = try container.decodeIfPresent(String.self, forKey: .displayId)
        let rawPolicy = try container.decodeIfPresent(String.self, forKey: .inputPolicy)
        inputPolicy = rawPolicy.flatMap(StreamInputControlMode.init(rawValue:))
        panicMutedGuests = try container.decodeIfPresent(Bool.self, forKey: .panicMutedGuests)
        port = try container.decodeIfPresent(UInt16.self, forKey: .port)
        salt = try container.decodeIfPresent(String.self, forKey: .salt)
        viewerTag = try container.decodeIfPresent(String.self, forKey: .viewerTag)
        aead = try? container.decodeIfPresent(MediaAead.self, forKey: .aead)
        reportEveryFrames = try container.decodeIfPresent(Int.self, forKey: .reportEveryFrames)
        maxFrameBytes = try container.decodeIfPresent(Int.self, forKey: .maxFrameBytes)
        audioChannels = try container.decodeIfPresent(Int.self, forKey: .audioChannels)
        capturedChannels = try container.decodeIfPresent(Int.self, forKey: .capturedChannels)
    }

    /// Synthesizes a ready-to-open `ScreenStreamOffer` directly from an HTTP 201 reply (`MS-MAC-01`).
    public func makeStreamOffer() -> ScreenStreamOffer? {
        guard let resolvedId = stream?.id ?? streamId,
              let salt, !salt.isEmpty,
              let viewerTag, !viewerTag.isEmpty else { return nil }
        let video: ScreenVideoStreamSpec? = stream.flatMap { entry in
            let codec = entry.codec.flatMap(ScreenVideoCodec.init(rawValue:)) ?? .hevc
            guard entry.width > 0 || entry.height > 0 || entry.fps > 0 else { return nil }
            return ScreenVideoStreamSpec(
                codec: codec,
                width: entry.width,
                height: entry.height,
                fps: max(30, entry.fps)
            )
        }
        let audio: ScreenAudioStreamSpec? = audioChannels.map { ch in
            ScreenAudioStreamSpec(channels: max(2, ch), capturedChannels: capturedChannels)
        }
        return ScreenStreamOffer(
            id: resolvedId,
            port: port ?? ProtocolConstants.defaultScreenPort,
            salt: salt,
            viewerTag: viewerTag,
            aead: aead ?? .aes256gcm,
            video: video,
            audio: audio,
            reportEveryFrames: max(1, reportEveryFrames ?? 1),
            maxFrameBytes: min(max(maxFrameBytes ?? ScreenMediaConstants.maxFrameBytes, 1), ScreenMediaConstants.maxFrameBytes)
        )
    }

    private static func decodeFastPath(from container: KeyedDecodingContainer<CodingKeys>) -> Int? {
        if let intVal = try? container.decodeIfPresent(Int.self, forKey: .fastPath) {
            return intVal
        }
        if let boolVal = try? container.decodeIfPresent(Bool.self, forKey: .fastPath) {
            return boolVal ? 1 : 0
        }
        return nil
    }
}

/// Structured error envelope returned by Protocol 8 endpoints (`409` / `503` carry fallback display & driver versions).
public struct MultiStreamErrorEnvelope: Decodable, Equatable, Sendable {
    public var ok: Bool
    public var error: String
    public var code: String?
    public var maxVirtualDisplays: Int?
    public var fallbackAttachDisplayId: String?
    public var installedVersion: String?
    public var bundledVersion: String?
    public var retryAfterSec: Int?

    public init(
        ok: Bool = false,
        error: String = "",
        code: String? = nil,
        maxVirtualDisplays: Int? = nil,
        fallbackAttachDisplayId: String? = nil,
        installedVersion: String? = nil,
        bundledVersion: String? = nil,
        retryAfterSec: Int? = nil
    ) {
        (self.ok, self.error, self.code) = (ok, error, code)
        (self.maxVirtualDisplays, self.fallbackAttachDisplayId) = (maxVirtualDisplays, fallbackAttachDisplayId)
        (self.installedVersion, self.bundledVersion, self.retryAfterSec) = (installedVersion, bundledVersion, retryAfterSec)
    }

    private enum CodingKeys: String, CodingKey {
        case ok, error, code, maxVirtualDisplays, fallbackAttachDisplayId
        case installedVersion, bundledVersion, retryAfterSec
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        ok = try container.decodeIfPresent(Bool.self, forKey: .ok) ?? false
        error = try container.decodeIfPresent(String.self, forKey: .error) ?? ""
        code = try container.decodeIfPresent(String.self, forKey: .code)
        maxVirtualDisplays = try container.decodeIfPresent(Int.self, forKey: .maxVirtualDisplays)
        fallbackAttachDisplayId = try container.decodeIfPresent(String.self, forKey: .fallbackAttachDisplayId)
        installedVersion = try container.decodeIfPresent(String.self, forKey: .installedVersion)
        bundledVersion = try container.decodeIfPresent(String.self, forKey: .bundledVersion)
        retryAfterSec = try container.decodeIfPresent(Int.self, forKey: .retryAfterSec)
    }
}

/// Admin-only viewer roster entry derived from `multiStream.streams[]` when owner
/// identity fields are present (empty for Guests per D-66).
public struct MultiStreamRosterEntryDto: Codable, Equatable, Hashable, Sendable, Identifiable {
    public var streamId: UInt32
    public var deviceId: String
    public var deviceName: String
    public var clientPlatform: String?
    public var displayId: String
    public var displayName: String
    public var isVirtualDisplay: Bool
    public var isSelf: Bool
    public var isAdmin: Bool
    public var inputMode: StreamInputControlMode
    public var playerSlot: Int?
    public var width: Int
    public var height: Int
    public var fps: Int
    public var codec: String?

    public var id: UInt32 {
        streamId
    }

    public init(
        streamId: UInt32,
        deviceId: String = "",
        deviceName: String = "",
        clientPlatform: String? = nil,
        displayId: String = "",
        displayName: String = "",
        isVirtualDisplay: Bool = false,
        isSelf: Bool = false,
        isAdmin: Bool = false,
        inputMode: StreamInputControlMode = .viewOnly,
        playerSlot: Int? = nil,
        width: Int = 0,
        height: Int = 0,
        fps: Int = 0,
        codec: String? = nil
    ) {
        self.streamId = streamId
        self.deviceId = deviceId
        self.deviceName = deviceName
        self.clientPlatform = clientPlatform
        self.displayId = displayId
        self.displayName = displayName
        self.isVirtualDisplay = isVirtualDisplay
        self.isSelf = isSelf
        self.isAdmin = isAdmin
        self.inputMode = inputMode
        self.playerSlot = playerSlot
        self.width = width
        self.height = height
        self.fps = fps
        self.codec = codec
    }

    public init(from entry: MultiStreamEntryDto) {
        streamId = entry.id
        deviceId = entry.deviceId
        deviceName = entry.deviceName
        clientPlatform = entry.clientPlatform
        displayId = entry.displayId
        displayName = entry.displayName
        isVirtualDisplay = entry.isVirtualDisplay
        isSelf = entry.isSelf
        isAdmin = entry.isAdmin
        inputMode = entry.inputMode
        playerSlot = entry.playerSlot
        width = entry.width
        height = entry.height
        fps = entry.fps
        codec = entry.codec
    }

    public init(from decoder: Decoder) throws {
        let entry = try MultiStreamEntryDto(from: decoder)
        self.init(from: entry)
    }
}
