// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import Foundation

func streamResolutionLabel(_ preset: StreamResolutionPreset, words: L10n = .app) -> String {
    switch preset {
    case .auto: words.auto
    case .native: words.nativeResolution
    case .r4k: "4K"
    case .r1440p: "1440p"
    case .r1080p: "1080p"
    case .r720p: "720p"
    }
}

func streamRefreshLabel(_ preset: StreamRefreshPreset, words: L10n = .app) -> String {
    preset == .auto ? words.auto : "\(preset.rawValue) Hz"
}

func streamBitrateLabel(_ kbps: Int, words: L10n = .app) -> String {
    if kbps <= 0 {
        return words.auto
    }
    let mbps = kbps / 1000
    if !canonicalBitratePresetsKbps.contains(kbps) {
        return words.bitrateSavedMbps(mbps)
    }
    return words.telemetryMbps(String(mbps))
}

func streamHdrLabel(_ preference: StreamHdrPreference, words: L10n = .app) -> String {
    switch preference {
    case .auto: words.auto
    case .on: words.hdrOnLabel
    case .off: words.hdrOffLabel
    }
}

func streamPacingLabel(_ mode: ScreenFramePacingMode, words: L10n = .app) -> String {
    switch mode {
    case .lowestLatency: words.pacingLowestLatency
    case .balanced: words.pacingBalanced
    case .smooth: words.pacingSmooth
    }
}

func streamCodecLabel(_ codec: StreamCodecPreference, words: L10n = .app) -> String {
    switch codec {
    case .auto: words.auto
    case .av1: "AV1"
    case .hevc: "HEVC"
    case .h264: "H.264"
    case .pyrowave: "PyroWave"
    }
}

func streamColorLabel(_ color: StreamColorPreference, words: L10n = .app) -> String {
    switch color {
    case .yuv420: words.chroma420
    case .yuv444: words.chroma444
    }
}

func streamSoundFormatLabel(_ format: StreamSoundFormatPreference, words: L10n = .app) -> String {
    switch format {
    case .auto: words.auto
    case .stereo: words.audioStereo
    case .surround51: words.audioSurround51
    case .surround71: words.audioSurround71
    }
}

func streamSoundStrategyLabel(_ strategy: StreamSoundStrategyPreference, words: L10n = .app) -> String {
    switch strategy {
    case .auto: words.auto
    case .virtualSink: words.virtualSound
    case .loopbackShared: words.sharedSpeakers
    }
}

func streamDisplayStrategyLabel(_ strategy: StreamDisplayStrategyPreference, words: L10n = .app) -> String {
    switch strategy {
    case .auto: words.auto
    case .virtual: words.virtualDisplay
    case .physical: words.physicalMonitor
    }
}

func streamSessionModeLabel(_ mode: StreamSessionModePreference, words: L10n = .app) -> String {
    switch mode {
    case .auto: words.auto
    case .game: words.gameMode
    case .desktop: words.desktopMode
    }
}
