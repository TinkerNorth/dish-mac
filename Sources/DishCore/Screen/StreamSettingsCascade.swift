// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.
//
// Sparse 3-tier stream settings override model (`Global -> Per-PC -> Per-Game`)
// and host capability gating (D-103).

import Foundation

/// Sparse 10-knob override where `nil` inherits the parent tier (`Default`).
public struct StreamSettingsOverride: Codable, Equatable, Hashable, Sendable {
    public var resolution: StreamResolutionPreset?
    public var refresh: StreamRefreshPreset?
    /// `nil` = inherit parent; `0` = explicitly Auto; `5_000...250_000` = manual cap.
    public var maxBitrateKbps: Int?
    public var hdr: StreamHdrPreference?
    public var pacingMode: ScreenFramePacingMode?
    public var codec: StreamCodecPreference?
    public var color: StreamColorPreference?
    public var soundFormat: StreamSoundFormatPreference?
    public var soundStrategy: StreamSoundStrategyPreference?
    public var displayStrategy: StreamDisplayStrategyPreference?
    public var sessionMode: StreamSessionModePreference?

    public init(
        resolution: StreamResolutionPreset? = nil,
        refresh: StreamRefreshPreset? = nil,
        maxBitrateKbps: Int? = nil,
        hdr: StreamHdrPreference? = nil,
        pacingMode: ScreenFramePacingMode? = nil,
        codec: StreamCodecPreference? = nil,
        color: StreamColorPreference? = nil,
        soundFormat: StreamSoundFormatPreference? = nil,
        soundStrategy: StreamSoundStrategyPreference? = nil,
        displayStrategy: StreamDisplayStrategyPreference? = nil,
        sessionMode: StreamSessionModePreference? = nil
    ) {
        self.resolution = resolution
        self.refresh = refresh
        self.maxBitrateKbps = maxBitrateKbps.map(StreamQuickSettings.clampedBitrateKbps)
        self.hdr = hdr
        self.pacingMode = pacingMode
        self.codec = codec
        self.color = color
        self.soundFormat = soundFormat
        self.soundStrategy = soundStrategy
        self.displayStrategy = displayStrategy
        self.sessionMode = sessionMode
    }

    public var isEmpty: Bool {
        customizedCount == 0
    }

    public var customizedCount: Int {
        let present: [Bool] = [
            resolution != nil,
            refresh != nil,
            maxBitrateKbps != nil,
            hdr != nil,
            pacingMode != nil,
            codec != nil,
            color != nil,
            soundFormat != nil,
            soundStrategy != nil,
            displayStrategy != nil,
            sessionMode != nil
        ]
        return present.filter(\.self).count
    }

    /// Converts a legacy flat `StreamQuickSettings` (pre-D-103) into sparse overrides,
    /// leaving untouched Auto/default knobs as `nil` so Global defaults inherit cleanly.
    public static func fromLegacy(_ legacy: StreamQuickSettings) -> StreamSettingsOverride {
        StreamSettingsOverride(
            resolution: legacy.resolution == .auto ? nil : legacy.resolution,
            refresh: legacy.refresh == .auto ? nil : legacy.refresh,
            maxBitrateKbps: legacy.maxBitrateKbps == 0 ? nil : legacy.maxBitrateKbps,
            hdr: legacy.hdr == .auto ? nil : legacy.hdr,
            pacingMode: legacy.pacingMode == .balanced ? nil : legacy.pacingMode,
            codec: legacy.codec == .auto ? nil : legacy.codec,
            color: legacy.color == .yuv420 ? nil : legacy.color,
            soundFormat: legacy.soundFormat == .auto ? nil : legacy.soundFormat,
            soundStrategy: legacy.soundStrategy == .auto ? nil : legacy.soundStrategy,
            displayStrategy: legacy.displayStrategy == .auto ? nil : legacy.displayStrategy,
            sessionMode: legacy.sessionMode == .auto ? nil : legacy.sessionMode
        )
    }

    /// Builds a minimal sparse override representing the diff from `parent` to `target`.
    public static func diff(from parent: StreamQuickSettings, to target: StreamQuickSettings) -> StreamSettingsOverride {
        StreamSettingsOverride(
            resolution: target.resolution == parent.resolution ? nil : target.resolution,
            refresh: target.refresh == parent.refresh ? nil : target.refresh,
            maxBitrateKbps: target.maxBitrateKbps == parent.maxBitrateKbps ? nil : target.maxBitrateKbps,
            hdr: target.hdr == parent.hdr ? nil : target.hdr,
            pacingMode: target.pacingMode == parent.pacingMode ? nil : target.pacingMode,
            codec: target.codec == parent.codec ? nil : target.codec,
            color: target.color == parent.color ? nil : target.color,
            soundFormat: target.soundFormat == parent.soundFormat ? nil : target.soundFormat,
            soundStrategy: target.soundStrategy == parent.soundStrategy ? nil : target.soundStrategy,
            displayStrategy: target.displayStrategy == parent.displayStrategy ? nil : target.displayStrategy,
            sessionMode: target.sessionMode == parent.sessionMode ? nil : target.sessionMode
        )
    }

    /// Applies this sparse override onto `parent`.
    public func applied(to parent: StreamQuickSettings) -> StreamQuickSettings {
        StreamQuickSettings(
            resolution: resolution ?? parent.resolution,
            refresh: refresh ?? parent.refresh,
            maxBitrateKbps: maxBitrateKbps ?? parent.maxBitrateKbps,
            hdr: hdr ?? parent.hdr,
            pacingMode: pacingMode ?? parent.pacingMode,
            codec: codec ?? parent.codec,
            color: color ?? parent.color,
            soundFormat: soundFormat ?? parent.soundFormat,
            soundStrategy: soundStrategy ?? parent.soundStrategy,
            displayStrategy: displayStrategy ?? parent.displayStrategy,
            sessionMode: sessionMode ?? parent.sessionMode
        )
    }

    /// True if any of the 9 Video/Session knobs is customized (D-110).
    public var hasVideoOverrides: Bool {
        resolution != nil
            || refresh != nil
            || maxBitrateKbps != nil
            || hdr != nil
            || pacingMode != nil
            || codec != nil
            || color != nil
            || displayStrategy != nil
            || sessionMode != nil
    }

    /// True if either Audio knob (`soundFormat` / `soundStrategy`) is customized (D-110).
    public var hasAudioOverrides: Bool {
        soundFormat != nil || soundStrategy != nil
    }

    /// Replaces strictly the 9 Video/Session knobs while preserving Audio overrides untouched (D-110).
    public func replacingVideo(from other: StreamSettingsOverride) -> StreamSettingsOverride {
        StreamSettingsOverride(
            resolution: other.resolution,
            refresh: other.refresh,
            maxBitrateKbps: other.maxBitrateKbps,
            hdr: other.hdr,
            pacingMode: other.pacingMode,
            codec: other.codec,
            color: other.color,
            soundFormat: soundFormat,
            soundStrategy: soundStrategy,
            displayStrategy: other.displayStrategy,
            sessionMode: other.sessionMode
        )
    }

    /// Replaces strictly the 2 Audio knobs while preserving Video/Session overrides untouched (D-110).
    public func replacingAudio(from other: StreamSettingsOverride) -> StreamSettingsOverride {
        StreamSettingsOverride(
            resolution: resolution,
            refresh: refresh,
            maxBitrateKbps: maxBitrateKbps,
            hdr: hdr,
            pacingMode: pacingMode,
            codec: codec,
            color: color,
            soundFormat: other.soundFormat,
            soundStrategy: other.soundStrategy,
            displayStrategy: displayStrategy,
            sessionMode: sessionMode
        )
    }

    public func clearingVideo() -> StreamSettingsOverride {
        replacingVideo(from: StreamSettingsOverride())
    }

    public func clearingAudio() -> StreamSettingsOverride {
        replacingAudio(from: StreamSettingsOverride())
    }
}

/// Host capability envelope used to gate unsupported D-103 options calmly (`Not supported on this PC`).
public struct StreamHostCapabilityGate: Equatable, Hashable, Sendable {
    public var supportsAv1: Bool
    public var supportsHevc: Bool
    public var supportsPyroWave: Bool
    public var supportsChroma444: Bool
    public var supportsHdr10: Bool
    public var supportsVirtualDisplay: Bool
    public var maxAudioChannels: Int
    public var isMoonlight: Bool

    public init(
        supportsAv1: Bool = true,
        supportsHevc: Bool = true,
        supportsPyroWave: Bool = false,
        supportsChroma444: Bool = true,
        supportsHdr10: Bool = true,
        supportsVirtualDisplay: Bool = true,
        maxAudioChannels: Int = 8,
        isMoonlight: Bool = false
    ) {
        self.supportsAv1 = supportsAv1
        self.supportsHevc = supportsHevc
        self.supportsPyroWave = supportsPyroWave
        self.supportsChroma444 = supportsChroma444
        self.supportsHdr10 = supportsHdr10
        self.supportsVirtualDisplay = supportsVirtualDisplay
        self.maxAudioChannels = max(2, maxAudioChannels)
        self.isMoonlight = isMoonlight
    }

    public static let unrestricted = StreamHostCapabilityGate()

    public func supports(codec: StreamCodecPreference) -> Bool {
        switch codec {
        case .auto, .h264: true
        case .av1: supportsAv1
        case .hevc: supportsHevc
        case .pyrowave: !isMoonlight && supportsPyroWave
        }
    }

    public func supports(color: StreamColorPreference) -> Bool {
        switch color {
        case .yuv420: true
        case .yuv444: supportsChroma444
        }
    }

    public func supports(soundFormat: StreamSoundFormatPreference) -> Bool {
        switch soundFormat {
        case .auto, .stereo: true
        case .surround51: maxAudioChannels >= 6
        case .surround71: maxAudioChannels >= 8
        }
    }

    public func supports(displayStrategy: StreamDisplayStrategyPreference) -> Bool {
        switch displayStrategy {
        case .auto, .physical: true
        case .virtual: supportsVirtualDisplay
        }
    }
}

/// Pure 3-tier inheritance cascade (`Global -> Per-PC -> Per-Game`) and Auto display formatter.
public enum StreamSettingsCascade {
    /// Stable composite persistence key for Per-Game overrides (`(connectionId, appId)`).
    public static func appOverrideKey(connectionId: String, appId: String) -> String {
        "\(connectionId)::\(appId)"
    }

    /// Resolves `Global -> Per-PC -> Per-Game` into concrete effective stream settings.
    public static func resolve(
        global: StreamQuickSettings,
        pc: StreamSettingsOverride = StreamSettingsOverride(),
        app: StreamSettingsOverride = StreamSettingsOverride()
    ) -> StreamQuickSettings {
        app.applied(to: pc.applied(to: global))
    }

    /// Resolves the parent settings that a Per-Game override inherits (`Global -> Per-PC`).
    public static func effectiveParent(
        global: StreamQuickSettings,
        pc: StreamSettingsOverride
    ) -> StreamQuickSettings {
        pc.applied(to: global)
    }

    /// Formats the live resolved display summary shown under `Settings › Streaming`
    /// (e.g. `3456×2234 · 120 Hz · HDR10`).
    public static func formatDisplaySummary(
        width: Int,
        height: Int,
        refreshHz: Int,
        hdr10: Bool,
        hdr10Label: String,
        sdrLabel: String
    ) -> String {
        let range = hdr10 ? hdr10Label : sdrLabel
        return "\(max(640, width))×\(max(360, height)) · \(max(30, refreshHz)) Hz · \(range)"
    }
}
