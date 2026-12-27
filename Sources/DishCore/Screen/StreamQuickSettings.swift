// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.
//
// Progressive-disclosure 6-control Stream Quick Settings (D-101) and
// `Off | Compact | Full` Telemetry HUD mode persistence models.

import Foundation

/// D-101 frame pacing mode (applied to Metal presenter & audio cushion).
public enum ScreenFramePacingMode: String, Codable, Equatable, Hashable, Sendable, CaseIterable {
    case lowestLatency = "lowest_latency"
    case balanced
    case smooth
}

/// D-101 progressive-disclosure Stream Quick Settings resolution presets.
public enum StreamResolutionPreset: String, Codable, Equatable, Hashable, Sendable, CaseIterable {
    case auto
    case r4k = "4k"
    case r1440p = "1440p"
    case r1080p = "1080p"
    case r720p = "720p"

    public var dimensions: (width: Int, height: Int) {
        switch self {
        case .auto: (0, 0)
        case .r4k: (3840, 2160)
        case .r1440p: (2560, 1440)
        case .r1080p: (1920, 1080)
        case .r720p: (1280, 720)
        }
    }
}

/// D-101 progressive-disclosure Stream Quick Settings refresh presets.
public enum StreamRefreshPreset: Int, Codable, Equatable, Hashable, Sendable, CaseIterable {
    case auto = 0
    case hz60 = 60
    case hz90 = 90
    case hz120 = 120
    case hz144 = 144
}

/// D-101 Stream Quick Settings HDR override.
public enum StreamHdrPreference: String, Codable, Equatable, Hashable, Sendable, CaseIterable {
    case auto
    case off
}

/// D-101 Stream Quick Settings codec override.
public enum StreamCodecPreference: String, Codable, Equatable, Hashable, Sendable, CaseIterable {
    case auto
    case av1
    case hevc
    case h264
    case pyrowave
}

/// D-101 Stream Quick Settings audio format preference.
public enum StreamSoundFormatPreference: Int, Codable, Equatable, Hashable, Sendable, CaseIterable {
    case auto = 0
    case stereo = 2
    case surround51 = 6
    case surround71 = 8
}

/// Per-PC remembered 6-control Stream Quick Settings (100% Auto by default, D-101).
public struct StreamQuickSettings: Codable, Equatable, Hashable, Sendable {
    public var resolution: StreamResolutionPreset
    public var refresh: StreamRefreshPreset
    /// `0` = Auto (adaptive); otherwise `5_000...250_000` kbps.
    public var maxBitrateKbps: Int
    public var hdr: StreamHdrPreference
    public var pacingMode: ScreenFramePacingMode
    public var codec: StreamCodecPreference
    public var soundFormat: StreamSoundFormatPreference

    public static let minManualBitrateMbps = 5
    public static let maxManualBitrateMbps = 250

    public init(
        resolution: StreamResolutionPreset = .auto,
        refresh: StreamRefreshPreset = .auto,
        maxBitrateKbps: Int = 0,
        hdr: StreamHdrPreference = .auto,
        pacingMode: ScreenFramePacingMode = .balanced,
        codec: StreamCodecPreference = .auto,
        soundFormat: StreamSoundFormatPreference = .auto
    ) {
        self.resolution = resolution
        self.refresh = refresh
        self.maxBitrateKbps = Self.clampedBitrateKbps(maxBitrateKbps)
        self.hdr = hdr
        self.pacingMode = pacingMode
        self.codec = codec
        self.soundFormat = soundFormat
    }

    public var isAllAuto: Bool {
        resolution == .auto
            && refresh == .auto
            && maxBitrateKbps == 0
            && hdr == .auto
            && pacingMode == .balanced
            && codec == .auto
            && soundFormat == .auto
    }

    public var wirePayload: StreamQuickSettingsWire {
        let dims = resolution.dimensions
        return StreamQuickSettingsWire(
            maxWidth: dims.width,
            maxHeight: dims.height,
            maxFps: refresh.rawValue,
            maxBitrateKbps: maxBitrateKbps,
            hdr: hdr.rawValue,
            codec: codec.rawValue,
            chroma: "auto",
            audioChannels: soundFormat.rawValue,
            pacingMode: pacingMode.rawValue
        )
    }

    public static func clampedBitrateKbps(_ kbps: Int) -> Int {
        guard kbps > 0 else { return 0 }
        return min(max(kbps, minManualBitrateMbps * 1000), maxManualBitrateMbps * 1000)
    }
}

/// Wire JSON object sent inside `POST /api/screen` `quickSettings` (Protocol 7).
public struct StreamQuickSettingsWire: Encodable, Equatable, Hashable, Sendable {
    public var maxWidth: Int
    public var maxHeight: Int
    public var maxFps: Int
    public var maxBitrateKbps: Int
    public var hdr: String
    public var codec: String
    public var chroma: String
    public var audioChannels: Int
    public var pacingMode: String

    public init(
        maxWidth: Int = 0,
        maxHeight: Int = 0,
        maxFps: Int = 0,
        maxBitrateKbps: Int = 0,
        hdr: String = "auto",
        codec: String = "auto",
        chroma: String = "auto",
        audioChannels: Int = 0,
        pacingMode: String = ScreenFramePacingMode.balanced.rawValue
    ) {
        self.maxWidth = maxWidth
        self.maxHeight = maxHeight
        self.maxFps = maxFps
        self.maxBitrateKbps = maxBitrateKbps
        self.hdr = hdr
        self.codec = codec
        self.chroma = chroma
        self.audioChannels = audioChannels
        self.pacingMode = pacingMode
    }
}

/// D-101 Live Telemetry HUD mode (`Off` by default, cycles `Off -> Compact -> Full`).
public enum PlayTelemetryHudMode: String, Codable, Equatable, Hashable, Sendable, CaseIterable {
    case off
    case compact
    case full

    public var isVisible: Bool {
        self != .off
    }

    public var next: PlayTelemetryHudMode {
        switch self {
        case .off: .compact
        case .compact: .full
        case .full: .off
        }
    }
}
