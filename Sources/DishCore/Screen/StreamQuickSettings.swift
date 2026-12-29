// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.
//
// Full 10-knob D-103 stream settings models (`Global -> Per-PC -> Per-Game -> Live`),
// Protocol 7 wire payloads, live reconfiguration path classification, and
// `Off | Compact | Full` Telemetry HUD mode persistence models.

import Foundation

/// D-101 / D-103 frame pacing mode (applied to Metal presenter & host FrameSchedule).
public enum ScreenFramePacingMode: String, Codable, Equatable, Hashable, Sendable, CaseIterable {
    case lowestLatency = "lowest_latency"
    case balanced
    case smooth
}

/// D-103 stream resolution presets (`Auto`, `720p`, `1080p`, `1440p`, `4K`, `Native`).
public enum StreamResolutionPreset: String, Codable, Equatable, Hashable, Sendable, CaseIterable {
    case auto
    case r720p = "720p"
    case r1080p = "1080p"
    case r1440p = "1440p"
    case r4k = "4k"
    case native

    public var dimensions: (width: Int, height: Int) {
        switch self {
        case .auto, .native: (0, 0)
        case .r720p: (1280, 720)
        case .r1080p: (1920, 1080)
        case .r1440p: (2560, 1440)
        case .r4k: (3840, 2160)
        }
    }

    public func resolvedDimensions(displayWidth: Int, displayHeight: Int) -> (width: Int, height: Int) {
        switch self {
        case .auto:
            return (0, 0)
        case .native:
            guard displayWidth > 0, displayHeight > 0 else { return (0, 0) }
            return (max(640, displayWidth & ~1), max(360, displayHeight & ~1))
        case .r720p, .r1080p, .r1440p, .r4k:
            return dimensions
        }
    }
}

/// D-103 stream refresh rate presets (`Auto`, `30` through `240 Hz`).
public enum StreamRefreshPreset: Int, Codable, Equatable, Hashable, Sendable, CaseIterable {
    case auto = 0
    case hz30 = 30
    case hz60 = 60
    case hz90 = 90
    case hz120 = 120
    case hz144 = 144
    case hz165 = 165
    case hz240 = 240
}

/// D-103 stream HDR override (`Auto`, `On (HDR10)`, `Off (SDR)`).
/// Canonical wire strings (`ERR-WIRE-05/12`): `"auto" | "hdr10" | "sdr"`;
/// decodes legacy persisted `"on" | "off"` losslessly.
public enum StreamHdrPreference: String, Codable, Equatable, Hashable, Sendable, CaseIterable {
    case auto
    case on
    case off

    public var wireValue: String {
        switch self {
        case .auto: "auto"
        case .on: "hdr10"
        case .off: "sdr"
        }
    }

    public init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        switch raw {
        case "on", "hdr10": self = .on
        case "off", "sdr": self = .off
        default: self = .auto
        }
    }
}

/// D-103 stream codec preference (`Auto`, `AV1`, `HEVC`, `H.264`, `PyroWave`).
public enum StreamCodecPreference: String, Codable, Equatable, Hashable, Sendable, CaseIterable {
    case auto
    case av1
    case hevc
    case h264
    case pyrowave
}

/// D-103 stream color subsampling preference (`4:2:0`, `4:4:4`).
public enum StreamColorPreference: String, Codable, Equatable, Hashable, Sendable, CaseIterable {
    case yuv420 = "420"
    case yuv444 = "444"
}

/// D-103 stream sound format preference (`Auto`, `Stereo`, `5.1 surround`, `7.1 surround`).
public enum StreamSoundFormatPreference: Int, Codable, Equatable, Hashable, Sendable, CaseIterable {
    case auto = 0
    case stereo = 2
    case surround51 = 6
    case surround71 = 8

    public func requestedChannels(outputMaxChannels: Int) -> Int {
        switch self {
        case .auto: (outputMaxChannels == 6 || outputMaxChannels == 8) ? outputMaxChannels : 2
        case .stereo: 2
        case .surround51: 6
        case .surround71: 8
        }
    }
}

/// Satellite PC sound capture strategy preference (`Auto`, `Virtual sound`, `Shared speakers`).
public enum StreamSoundStrategyPreference: String, Codable, Equatable, Hashable, Sendable, CaseIterable {
    case auto
    case virtualSink = "virtual_sink"
    case loopbackShared = "loopback_shared"
}

/// Estimated Satellite adaptive Auto bitrate window for a resolved video mode.
public struct SatelliteAutoBitrateRange: Equatable, Sendable {
    public var floorMbps: Int
    public var startMbps: Int
    public var ceilingMbps: Int
    public var width: Int
    public var height: Int
    public var fps: Int

    public init(floorMbps: Int = 2, startMbps: Int, ceilingMbps: Int, width: Int, height: Int, fps: Int) {
        self.floorMbps = floorMbps
        self.startMbps = startMbps
        self.ceilingMbps = ceilingMbps
        self.width = width
        self.height = height
        self.fps = fps
    }
}

/// D-103 session-level display strategy request (`Auto`, `Virtual display`, `Physical monitor`).
public enum StreamDisplayStrategyPreference: String, Codable, Equatable, Hashable, Sendable, CaseIterable {
    case auto
    case virtual
    case physical
}

/// D-103 session input mode preference (`Auto`, `Game`, `Desktop`).
public enum StreamSessionModePreference: String, Codable, Equatable, Hashable, Sendable, CaseIterable {
    case auto
    case game
    case desktop
}

/// D-103 live mid-stream reconfiguration path classification.
public enum StreamLiveReconfigurePath: Equatable, Sendable {
    /// No active stream change required.
    case none
    /// Fast Path 1: 0 ms lock-free atomic (`Bitrate`, `Frame pacing`), zero pill.
    case fastPath1Atomic
    /// Fast Path 2: seamless in-place on Satellite Protocol 7 (`Applying…`).
    case fastPath2InPlace
    /// Fast Path 3: seamless reconnect or codec/chroma/audio swap (`Switching…`).
    case fastPath3Reconnect
}

/// Live transient status pill shown during mid-stream settings application (D-103).
public enum StreamLiveReconfigureState: Equatable, Sendable {
    case idle
    case applying
    case switching
}

/// Complete 10-knob stream settings (100% Auto / Balanced / 4:2:0 by default, D-103).
public struct StreamQuickSettings: Codable, Equatable, Hashable, Sendable {
    public var resolution: StreamResolutionPreset
    public var refresh: StreamRefreshPreset
    /// `0` = Auto (adaptive); otherwise `5_000...250_000` kbps.
    public var maxBitrateKbps: Int
    public var hdr: StreamHdrPreference
    public var pacingMode: ScreenFramePacingMode
    public var codec: StreamCodecPreference
    public var color: StreamColorPreference
    public var soundFormat: StreamSoundFormatPreference
    public var soundStrategy: StreamSoundStrategyPreference
    public var displayStrategy: StreamDisplayStrategyPreference
    public var sessionMode: StreamSessionModePreference

    public static let minManualBitrateMbps = 5
    public static let maxManualBitrateMbps = 250

    public init(
        resolution: StreamResolutionPreset = .auto,
        refresh: StreamRefreshPreset = .auto,
        maxBitrateKbps: Int = 0,
        hdr: StreamHdrPreference = .auto,
        pacingMode: ScreenFramePacingMode = .balanced,
        codec: StreamCodecPreference = .auto,
        color: StreamColorPreference = .yuv420,
        soundFormat: StreamSoundFormatPreference = .auto,
        soundStrategy: StreamSoundStrategyPreference = .auto,
        displayStrategy: StreamDisplayStrategyPreference = .auto,
        sessionMode: StreamSessionModePreference = .auto
    ) {
        self.resolution = resolution
        self.refresh = refresh
        self.maxBitrateKbps = Self.clampedBitrateKbps(maxBitrateKbps)
        self.hdr = hdr
        self.pacingMode = pacingMode
        self.codec = codec
        self.color = color
        self.soundFormat = soundFormat
        self.soundStrategy = soundStrategy
        self.displayStrategy = displayStrategy
        self.sessionMode = sessionMode
    }

    private enum CodingKeys: String, CodingKey {
        case resolution, refresh, maxBitrateKbps, hdr, pacingMode, codec
        case color, soundFormat, soundStrategy, displayStrategy, sessionMode
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        resolution = (try? container.decodeIfPresent(StreamResolutionPreset.self, forKey: .resolution)) ?? .auto
        refresh = (try? container.decodeIfPresent(StreamRefreshPreset.self, forKey: .refresh)) ?? .auto
        let rawBitrate = (try? container.decodeIfPresent(Int.self, forKey: .maxBitrateKbps)) ?? 0
        maxBitrateKbps = Self.clampedBitrateKbps(rawBitrate)
        hdr = (try? container.decodeIfPresent(StreamHdrPreference.self, forKey: .hdr)) ?? .auto
        pacingMode = (try? container.decodeIfPresent(ScreenFramePacingMode.self, forKey: .pacingMode)) ?? .balanced
        codec = (try? container.decodeIfPresent(StreamCodecPreference.self, forKey: .codec)) ?? .auto
        color = (try? container.decodeIfPresent(StreamColorPreference.self, forKey: .color)) ?? .yuv420
        soundFormat = (try? container.decodeIfPresent(StreamSoundFormatPreference.self, forKey: .soundFormat)) ?? .auto
        soundStrategy = (try? container.decodeIfPresent(StreamSoundStrategyPreference.self, forKey: .soundStrategy)) ?? .auto
        displayStrategy = (try? container.decodeIfPresent(StreamDisplayStrategyPreference.self, forKey: .displayStrategy)) ?? .auto
        sessionMode = (try? container.decodeIfPresent(StreamSessionModePreference.self, forKey: .sessionMode)) ?? .auto
    }

    public var isAllAuto: Bool {
        resolution == .auto
            && refresh == .auto
            && maxBitrateKbps == 0
            && hdr == .auto
            && pacingMode == .balanced
            && codec == .auto
            && color == .yuv420
            && soundFormat == .auto
            && soundStrategy == .auto
            && displayStrategy == .auto
            && sessionMode == .auto
    }

    public var wirePayload: StreamQuickSettingsWire {
        wirePayload(displayWidth: 0, displayHeight: 0)
    }

    public func wirePayload(displayWidth: Int, displayHeight: Int) -> StreamQuickSettingsWire {
        let dims = resolution.resolvedDimensions(displayWidth: displayWidth, displayHeight: displayHeight)
        return StreamQuickSettingsWire(
            maxWidth: dims.width,
            maxHeight: dims.height,
            maxFps: refresh.rawValue,
            maxBitrateKbps: maxBitrateKbps,
            hdr: hdr.wireValue,
            codec: codec.rawValue,
            chroma: color.rawValue,
            audioChannels: soundFormat.rawValue,
            soundStrategy: soundStrategy.rawValue,
            pacingMode: pacingMode.rawValue,
            displayStrategy: displayStrategy.rawValue,
            sessionMode: sessionMode.rawValue
        )
    }

    /// Mirrors Satellite's adaptive rate-control starting rate and 2..150 Mbps ceiling.
    public static func estimateSatelliteAutoBitrateRange(
        width: Int,
        height: Int,
        fps: Int,
        codec: StreamCodecPreference,
        av1Supported: Bool,
        hevcSupported: Bool
    ) -> SatelliteAutoBitrateRange {
        let safeW = max(320, width)
        let safeH = max(240, height)
        let safeFps = min(max(fps, 24), 480)
        let bpp: Double = switch codec {
        case .av1: 0.09
        case .hevc: 0.11
        case .h264: 0.16
        case .pyrowave: 0.24
        case .auto: av1Supported ? 0.09 : (hevcSupported ? 0.11 : 0.16)
        }
        let rawStart = (Double(safeW) * Double(safeH) * Double(safeFps) * bpp) / 1_000_000.0
        let startMbps = min(max(Int(rawStart.rounded()), 2), 150)
        let ceilingMbps = min(max(startMbps * 3, startMbps), 150)
        return SatelliteAutoBitrateRange(
            floorMbps: 2,
            startMbps: startMbps,
            ceilingMbps: ceilingMbps,
            width: safeW,
            height: safeH,
            fps: safeFps
        )
    }

    /// Classifies which D-103 live reconfiguration path applies when moving from `previous` to `next`.
    public static func liveReconfigurePath(
        from previous: StreamQuickSettings,
        to next: StreamQuickSettings,
        isMoonlight: Bool
    ) -> StreamLiveReconfigurePath {
        guard previous != next else { return .none }
        let fastPath3Changed = previous.codec != next.codec
            || previous.color != next.color
            || previous.soundFormat != next.soundFormat
        let fastPath2Changed = previous.resolution != next.resolution
            || previous.refresh != next.refresh
            || previous.hdr != next.hdr
            || previous.displayStrategy != next.displayStrategy
            || previous.sessionMode != next.sessionMode
        let fastPath1Changed = previous.maxBitrateKbps != next.maxBitrateKbps
            || previous.pacingMode != next.pacingMode
            || previous.soundStrategy != next.soundStrategy

        if isMoonlight {
            let moonlightNeedsReconnect = fastPath3Changed
                || previous.resolution != next.resolution
                || previous.refresh != next.refresh
                || previous.hdr != next.hdr
                || previous.displayStrategy != next.displayStrategy
                || previous.maxBitrateKbps != next.maxBitrateKbps
            if moonlightNeedsReconnect {
                return .fastPath3Reconnect
            }
            let localOnly = previous.pacingMode != next.pacingMode || previous.sessionMode != next.sessionMode
            return localOnly ? .fastPath1Atomic : .none
        }

        if fastPath3Changed {
            return .fastPath3Reconnect
        }
        if fastPath2Changed {
            return .fastPath2InPlace
        }
        return fastPath1Changed ? .fastPath1Atomic : .none
    }

    public static func clampedBitrateKbps(_ kbps: Int) -> Int {
        guard kbps > 0 else { return 0 }
        return min(max(kbps, minManualBitrateMbps * 1000), maxManualBitrateMbps * 1000)
    }
}

/// Wire JSON object sent inside `POST /api/screen` `quickSettings` (Protocol 7 / D-103).
/// Explicitly sends `maxBitrateKbps: 0` when resetting back to Auto.
public struct StreamQuickSettingsWire: Encodable, Equatable, Hashable, Sendable {
    public var maxWidth: Int
    public var maxHeight: Int
    public var maxFps: Int
    public var maxBitrateKbps: Int
    public var hdr: String
    public var codec: String
    public var chroma: String
    public var audioChannels: Int
    public var soundStrategy: String
    public var pacingMode: String
    public var displayStrategy: String
    public var sessionMode: String

    public init(
        maxWidth: Int = 0,
        maxHeight: Int = 0,
        maxFps: Int = 0,
        maxBitrateKbps: Int = 0,
        hdr: String = "auto",
        codec: String = "auto",
        chroma: String = "420",
        audioChannels: Int = 0,
        soundStrategy: String = "auto",
        pacingMode: String = ScreenFramePacingMode.balanced.rawValue,
        displayStrategy: String = "auto",
        sessionMode: String = "auto"
    ) {
        self.maxWidth = maxWidth
        self.maxHeight = maxHeight
        self.maxFps = maxFps
        self.maxBitrateKbps = maxBitrateKbps
        self.hdr = hdr
        self.codec = codec
        self.chroma = chroma
        self.audioChannels = audioChannels
        self.soundStrategy = soundStrategy
        self.pacingMode = pacingMode
        self.displayStrategy = displayStrategy
        self.sessionMode = sessionMode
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
