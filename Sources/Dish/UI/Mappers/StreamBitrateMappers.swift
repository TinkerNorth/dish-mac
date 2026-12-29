// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishEngine
import Foundation

/// Pure view model for the contextual bitrate explanation and collapsible bitrate guide.
struct StreamBitrateGuideVisual: Equatable {
    let explanation: String
    let showGuideLabel: String
    let hideGuideLabel: String
    let guideLines: [String]
}

func streamBitrateGuideVisual(
    effectiveSettings: StreamQuickSettings,
    displayMetrics: ScreenDisplayMetrics,
    gate: StreamHostCapabilityGate,
    words: L10n = .app
) -> StreamBitrateGuideVisual {
    let explanation = streamBitrateExplanationText(
        effectiveSettings: effectiveSettings,
        displayMetrics: displayMetrics,
        gate: gate,
        words: words
    )
    let lines = [
        words.bitrateGuideTierAuto,
        words.bitrateGuideTier5,
        words.bitrateGuideTier10,
        words.bitrateGuideTier20,
        words.bitrateGuideTier35,
        words.bitrateGuideTier50,
        words.bitrateGuideTier80,
        words.bitrateGuideTier100,
        words.bitrateGuideTier150,
        words.bitrateGuideTier200,
        words.bitrateGuideTier250
    ]
    return StreamBitrateGuideVisual(
        explanation: explanation,
        showGuideLabel: words.bitrateGuideShow,
        hideGuideLabel: words.bitrateGuideHide,
        guideLines: lines
    )
}

func streamBitrateExplanationText(
    effectiveSettings: StreamQuickSettings,
    displayMetrics: ScreenDisplayMetrics,
    gate: StreamHostCapabilityGate,
    words: L10n = .app
) -> String {
    let mbps = effectiveSettings.maxBitrateKbps / 1000
    if gate.isMoonlight {
        return mbps <= 0 ? words.bitrateExplainAutoMoonlight : words.bitrateExplainMoonlightManual(mbps)
    }
    if mbps <= 0 {
        let dims = effectiveBitrateDimensions(settings: effectiveSettings, metrics: displayMetrics)
        let fps = effectiveSettings.refresh == .auto ? max(30, displayMetrics.refreshHz) : effectiveSettings.refresh.rawValue
        let range = StreamQuickSettings.estimateSatelliteAutoBitrateRange(
            width: dims.width,
            height: dims.height,
            fps: fps,
            codec: effectiveSettings.codec,
            av1Supported: gate.supportsAv1,
            hevcSupported: gate.supportsHevc
        )
        return words.bitrateExplainAutoSatellite(range.ceilingMbps, range.startMbps, range.width, range.height, range.fps)
    }
    return manualSatelliteBitrateExplanation(mbps: mbps, words: words)
}

private func effectiveBitrateDimensions(
    settings: StreamQuickSettings,
    metrics: ScreenDisplayMetrics
) -> (width: Int, height: Int) {
    let explicit = settings.resolution.resolvedDimensions(displayWidth: metrics.width, displayHeight: metrics.height)
    if explicit.width > 0, explicit.height > 0 {
        return explicit
    }
    return (max(640, metrics.width), max(360, metrics.height))
}

private func manualSatelliteBitrateExplanation(mbps: Int, words: L10n) -> String {
    switch mbps {
    case ...10:
        words.bitrateExplainLowCap(mbps)
    case 11 ... 20:
        words.bitrateExplainBusyWifiCap(mbps)
    case 21 ... 50:
        words.bitrateExplainStrongWifiCap(mbps)
    case 51 ... 100:
        words.bitrateExplainFastNetworkCap(mbps)
    case 101 ... 150:
        words.bitrateExplainGigabitCap(mbps)
    default:
        words.bitrateExplainLanUltraCap(mbps)
    }
}
