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

    public init(codec: ScreenVideoCodec, maxWidth: Int, maxHeight: Int, maxFps: Int) {
        self.codec = codec
        self.maxWidth = maxWidth
        self.maxHeight = maxHeight
        self.maxFps = maxFps
    }
}

public struct ScreenViewerDisplay: Encodable, Equatable, Sendable {
    public var width: Int
    public var height: Int
    public var refreshHz: Int

    public init(width: Int, height: Int, refreshHz: Int) {
        self.width = width
        self.height = height
        self.refreshHz = refreshHz
    }
}

public struct ScreenViewerAudioCap: Encodable, Equatable, Sendable {
    public var codecs: [String]
    public var maxChannels: Int

    public init(codecs: [String] = ["opus"], maxChannels: Int = ScreenMediaConstants.audioChannels) {
        self.codecs = codecs
        self.maxChannels = maxChannels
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

    public init(
        port: UInt16,
        salt: String,
        video: [ScreenViewerVideoCap],
        display: ScreenViewerDisplay,
        audio: ScreenViewerAudioCap = ScreenViewerAudioCap(),
        aead: [MediaAead],
        link: ScreenLinkKind = .wifi
    ) {
        self.port = port
        self.salt = salt
        self.video = video
        self.display = display
        self.audio = audio
        self.aead = aead
        self.link = link
    }
}

/// Sparse `POST /api/screen` write delta: ONLY non-nil fields are encoded.
public struct ScreenWriteDelta: Encodable, Equatable, Sendable {
    public var app: String?
    public var video: String?
    public var audio: String?
    public var keep: UInt32?
    public var viewer: ScreenViewerDescriptor?

    public init(
        app: String? = nil,
        video: String? = nil,
        audio: String? = nil,
        keep: UInt32? = nil,
        viewer: ScreenViewerDescriptor? = nil
    ) {
        self.app = app
        self.video = video
        self.audio = audio
        self.keep = keep
        self.viewer = viewer
    }

    public var isEmpty: Bool {
        app == nil && video == nil && audio == nil
    }

    private enum CodingKeys: String, CodingKey {
        case app, video, audio, keep, viewer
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
