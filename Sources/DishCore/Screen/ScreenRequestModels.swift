// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.
//
// Request DTOs for `POST /api/screen` sparse delta writes and persisted
// per-PC screen-grant memory.

import Foundation

public struct ScreenViewerVideoCap: Encodable, Equatable, Sendable {
    public var codec: ScreenVideoCodec
    public var maxWidth: Int
    public var maxHeight: Int
    public var maxFps: Int
    public var hdr10: Bool
    public var chroma: [ScreenChromaSubsampling]

    public init(
        codec: ScreenVideoCodec,
        maxWidth: Int,
        maxHeight: Int,
        maxFps: Int,
        hdr10: Bool = false,
        chroma: [ScreenChromaSubsampling] = [.yuv420]
    ) {
        self.codec = codec
        self.maxWidth = maxWidth
        self.maxHeight = maxHeight
        self.maxFps = maxFps
        self.hdr10 = hdr10
        self.chroma = chroma
    }
}

public struct ScreenViewerDisplay: Encodable, Equatable, Sendable {
    public var width: Int
    public var height: Int
    public var refreshHz: Int
    public var hdr10: Bool
    public var maxLuminanceNits: Int?

    public init(
        width: Int,
        height: Int,
        refreshHz: Int,
        hdr10: Bool = false,
        maxLuminanceNits: Int? = nil
    ) {
        self.width = width
        self.height = height
        self.refreshHz = refreshHz
        self.hdr10 = hdr10
        self.maxLuminanceNits = maxLuminanceNits
    }

    private enum CodingKeys: String, CodingKey {
        case width, height, refreshHz, hdr10, maxLuminanceNits
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(width, forKey: .width)
        try container.encode(height, forKey: .height)
        try container.encode(refreshHz, forKey: .refreshHz)
        try container.encode(hdr10, forKey: .hdr10)
        if let maxLuminanceNits, maxLuminanceNits > 0 {
            try container.encode(maxLuminanceNits, forKey: .maxLuminanceNits)
        }
    }
}

public struct ScreenViewerAudioCap: Encodable, Equatable, Sendable {
    public var codecs: [String]
    public var maxChannels: Int
    public var preferredChannels: Int?

    public init(
        codecs: [String] = ["opus"],
        maxChannels: Int = ScreenMediaConstants.maxAudioChannels,
        preferredChannels: Int? = nil
    ) {
        self.codecs = codecs
        self.maxChannels = maxChannels
        self.preferredChannels = preferredChannels
    }
}

public enum ScreenLinkKind: String, Encodable, Equatable, Sendable {
    case wifi
    case ethernet
    case usb
}

public struct ScreenViewerDescriptor: Encodable, Equatable, Sendable {
    public var port: UInt16
    public var salt: String
    public var video: [ScreenViewerVideoCap]
    public var display: ScreenViewerDisplay
    public var audio: ScreenViewerAudioCap
    public var aead: [MediaAead]
    public var link: ScreenLinkKind
    public var cursor: Bool
    public let liveCodecSwitch: Bool
    public let liveAudioSwitch: Bool

    public init(
        port: UInt16,
        salt: String,
        video: [ScreenViewerVideoCap],
        display: ScreenViewerDisplay,
        audio: ScreenViewerAudioCap = ScreenViewerAudioCap(),
        aead: [MediaAead],
        link: ScreenLinkKind = .wifi,
        cursor: Bool = false,
        liveCodecSwitch: Bool = true,
        liveAudioSwitch: Bool = true
    ) {
        self.port = port
        self.salt = salt
        self.video = video
        self.display = display
        self.audio = audio
        self.aead = aead
        self.link = link
        self.cursor = cursor
        self.liveCodecSwitch = liveCodecSwitch
        self.liveAudioSwitch = liveAudioSwitch
    }
}

/// Sparse `POST /api/screen` write delta: ONLY non-nil fields are encoded.
public struct ScreenWriteDelta: Encodable, Equatable, Sendable {
    public var app: String?
    public var video: String?
    public var audio: String?
    public var keep: UInt32?
    public var viewer: ScreenViewerDescriptor?
    public var sessionMode: String?
    public var onGameExit: String?
    public var quickSettings: StreamQuickSettingsWire?

    public init(
        app: String? = nil,
        video: String? = nil,
        audio: String? = nil,
        keep: UInt32? = nil,
        viewer: ScreenViewerDescriptor? = nil,
        sessionMode: String? = nil,
        onGameExit: String? = nil,
        quickSettings: StreamQuickSettingsWire? = nil
    ) {
        self.app = app
        self.video = video
        self.audio = audio
        self.keep = keep
        self.viewer = viewer
        self.sessionMode = sessionMode
        self.onGameExit = onGameExit
        self.quickSettings = quickSettings
    }

    public var isEmpty: Bool {
        app == nil && video == nil && audio == nil && sessionMode == nil && quickSettings == nil
    }

    private enum CodingKeys: String, CodingKey {
        case app, video, audio, keep, viewer, sessionMode, onGameExit, quickSettings
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        if let app {
            try container.encode(app, forKey: .app)
        }
        if let video {
            try container.encode(video, forKey: .video)
        }
        if let audio {
            try container.encode(audio, forKey: .audio)
        }
        if let keep {
            try container.encode(keep, forKey: .keep)
        }
        if let viewer {
            try container.encode(viewer, forKey: .viewer)
        }
        if let sessionMode {
            try container.encode(sessionMode, forKey: .sessionMode)
        }
        if let onGameExit {
            try container.encode(onGameExit, forKey: .onGameExit)
        }
        if let quickSettings {
            try container.encode(quickSettings, forKey: .quickSettings)
        }
    }
}

/// Per-PC persisted memory of screen grant and last-seen apps so Play cards
/// stay visible and their tiles stay live while Not connected / Connecting.
public struct RememberedScreenGrant: Codable, Equatable, Sendable {
    public var granted: Bool
    public var apps: [ScreenApp]

    public init(granted: Bool = false, apps: [ScreenApp] = []) {
        self.granted = granted
        self.apps = apps
    }
}
