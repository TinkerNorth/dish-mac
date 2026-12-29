// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.
//
// Pure D-110 Video vs Audio stream settings domain types (arch/03 Phase 0).
// Splits the 9 Video/Session knobs from the 2 Audio knobs at the type level so
// Video stream and Audio stream popovers, Save, and Reset never cross-contaminate.

import Foundation

/// Strictly the 9 Video & Session knobs exposed in the `Video stream` popover (D-110).
public struct VideoStreamSettings: Codable, Equatable, Hashable, Sendable {
    public var resolution: StreamResolutionPreset
    public var refresh: StreamRefreshPreset
    public var maxBitrateKbps: Int
    public var hdr: StreamHdrPreference
    public var pacingMode: ScreenFramePacingMode
    public var codec: StreamCodecPreference
    public var color: StreamColorPreference
    public var displayStrategy: StreamDisplayStrategyPreference
    public var sessionMode: StreamSessionModePreference

    public init(
        resolution: StreamResolutionPreset = .auto,
        refresh: StreamRefreshPreset = .auto,
        maxBitrateKbps: Int = 0,
        hdr: StreamHdrPreference = .auto,
        pacingMode: ScreenFramePacingMode = .balanced,
        codec: StreamCodecPreference = .auto,
        color: StreamColorPreference = .yuv420,
        displayStrategy: StreamDisplayStrategyPreference = .auto,
        sessionMode: StreamSessionModePreference = .auto
    ) {
        self.resolution = resolution
        self.refresh = refresh
        self.maxBitrateKbps = StreamQuickSettings.clampedBitrateKbps(maxBitrateKbps)
        self.hdr = hdr
        self.pacingMode = pacingMode
        self.codec = codec
        self.color = color
        self.displayStrategy = displayStrategy
        self.sessionMode = sessionMode
    }
}

/// Strictly the 2 Audio knobs exposed in the `Audio stream` popover (D-110).
public struct AudioStreamSettings: Codable, Equatable, Hashable, Sendable {
    public var soundFormat: StreamSoundFormatPreference
    public var soundStrategy: StreamSoundStrategyPreference

    public init(
        soundFormat: StreamSoundFormatPreference = .auto,
        soundStrategy: StreamSoundStrategyPreference = .auto
    ) {
        self.soundFormat = soundFormat
        self.soundStrategy = soundStrategy
    }
}

public extension StreamQuickSettings {
    /// Extracts only the 9 Video/Session knobs.
    var videoSettings: VideoStreamSettings {
        get {
            VideoStreamSettings(
                resolution: resolution,
                refresh: refresh,
                maxBitrateKbps: maxBitrateKbps,
                hdr: hdr,
                pacingMode: pacingMode,
                codec: codec,
                color: color,
                displayStrategy: displayStrategy,
                sessionMode: sessionMode
            )
        }
        set {
            resolution = newValue.resolution
            refresh = newValue.refresh
            maxBitrateKbps = StreamQuickSettings.clampedBitrateKbps(newValue.maxBitrateKbps)
            hdr = newValue.hdr
            pacingMode = newValue.pacingMode
            codec = newValue.codec
            color = newValue.color
            displayStrategy = newValue.displayStrategy
            sessionMode = newValue.sessionMode
        }
    }

    /// Extracts only the 2 Audio knobs.
    var audioSettings: AudioStreamSettings {
        get {
            AudioStreamSettings(soundFormat: soundFormat, soundStrategy: soundStrategy)
        }
        set {
            soundFormat = newValue.soundFormat
            soundStrategy = newValue.soundStrategy
        }
    }
}

public extension StreamSettingsOverride {
    /// True when either Audio-domain knob (`soundFormat` or `soundStrategy`) has a persisted override.
    var hasAudioOverride: Bool {
        soundFormat != nil || soundStrategy != nil
    }
}
