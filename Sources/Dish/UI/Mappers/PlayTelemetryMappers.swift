// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishEngine
import Foundation
import SwiftUI

/// Single styled line inside the opt-in non-interactive 2 Hz Telemetry HUD.
struct PlayTelemetryHudLine: Equatable, Identifiable {
    let id: Int
    let text: String
    let tone: Color
}

/// Pure multi-line state for the opt-in non-interactive 2 Hz Telemetry HUD (D-96 / D-101).
struct PlayTelemetryHudState: Equatable {
    let lines: [String]

    var styledLines: [PlayTelemetryHudLine] {
        lines.enumerated().map { index, line in
            PlayTelemetryHudLine(
                id: index,
                text: line,
                tone: index == 0 ? DishTheme.telemetryHudText : DishTheme.telemetryHudMuted
            )
        }
    }
}

func playTelemetryHudTopPadding(overlayVisible: Bool, topSafeInset: CGFloat) -> CGFloat {
    let base = overlayVisible
        ? DishSize.playPillTopInset + DishSize.playTelemetryClearance
        : DishSize.playPillTopInset
    return base + max(0, topSafeInset)
}

/// Pure visual state for the Telemetry `Off | Compact | Full` button inside the command overlay.
struct PlayTelemetryToggleState: Equatable {
    let label: String
    let isOn: Bool
    let tint: Color?
}

/// Backwards-compatible Compact HUD state helper.
func playTelemetryHudLeafState(
    enabled: Bool,
    telemetry: ScreenMediaTelemetry,
    words: L10n = .app
) -> PlayTelemetryHudState? {
    playTelemetryHudLeafState(
        mode: enabled ? .compact : .off,
        telemetry: telemetry,
        perStage: ScreenTelemetrySnapshot(),
        words: words
    )
}

/// Full 3-mode Telemetry HUD state (`Off | Compact | Full`) displaying all 14 D-95
/// fields in `Full` mode and omitting any unmeasured field cleanly (D-101).
func playTelemetryHudLeafState(
    mode: PlayTelemetryHudMode,
    telemetry: ScreenMediaTelemetry,
    perStage: ScreenTelemetrySnapshot,
    words: L10n = .app
) -> PlayTelemetryHudState? {
    switch mode {
    case .off:
        nil
    case .compact:
        playTelemetryHudState(telemetry, words: words)
    case .full:
        playTelemetryFullHudState(telemetry: telemetry, perStage: perStage, words: words)
    }
}

func playTelemetryToggleState(enabled: Bool, words: L10n = .app) -> PlayTelemetryToggleState {
    playTelemetryToggleState(mode: enabled ? .compact : .off, words: words)
}

func playTelemetryToggleState(mode: PlayTelemetryHudMode, words: L10n = .app) -> PlayTelemetryToggleState {
    let suffix: String = switch mode {
    case .off: words.off
    case .compact: words.telemetryCompact
    case .full: words.telemetryFull
    }
    return PlayTelemetryToggleState(
        label: words.telemetryModeLabel(suffix),
        isOn: mode != .off,
        tint: mode != .off ? DishTheme.primary : nil
    )
}

/// Pure 2 Hz D-96 Compact Telemetry HUD mapper: up to 4 compact tabular-mono lines.
func playTelemetryHudState(_ telemetry: ScreenMediaTelemetry, words: L10n = .app) -> PlayTelemetryHudState {
    var lines: [String] = []
    if telemetry.width > 0, telemetry.height > 0 {
        lines.append(words.pictureFigures(telemetry.width, telemetry.height, telemetry.fps))
    }
    if let codecLine = telemetryCodecLine(telemetry, words: words) {
        lines.append(codecLine)
    }
    if let latencyLine = telemetryLatencyLine(telemetry, words: words) {
        lines.append(latencyLine)
    }
    lines.append(telemetryNetworkAudioLine(telemetry, words: words))
    return PlayTelemetryHudState(lines: lines)
}

/// Pure 2 Hz D-95 / D-101 Full Telemetry HUD mapper: renders all measured fields
/// of the 14-field per-stage snapshot and omits unmeasured fields cleanly.
private func playTelemetryFullHudState(
    telemetry: ScreenMediaTelemetry,
    perStage: ScreenTelemetrySnapshot,
    words: L10n
) -> PlayTelemetryHudState {
    var lines = playTelemetryHudState(telemetry, words: words).lines
    if let pipeline = fullHudPipelineLine(perStage, words: words) {
        lines.append(pipeline)
    }
    if let stages = fullHudStageLine(perStage, words: words) {
        lines.append(stages)
    }
    if let health = fullHudHealthLine(perStage, words: words) {
        lines.append(health)
    }
    return PlayTelemetryHudState(lines: lines)
}

private func fullHudPipelineLine(_ perStage: ScreenTelemetrySnapshot, words: L10n) -> String? {
    var parts: [String] = []
    if let enc = perStage.encoderName, !enc.isEmpty {
        parts.append(enc)
    }
    if perStage.hdrActive {
        parts.append(words.hdr10Label)
    }
    if let strategy = perStage.strategyActive ?? perStage.displayMode {
        parts.append(displayStrategyLabel(strategy, words: words))
    }
    if perStage.softwareEncoder {
        parts.append(words.softwareEncoding)
    }
    return parts.isEmpty ? nil : parts.joined(separator: " · ")
}

private func fullHudStageLine(_ perStage: ScreenTelemetrySnapshot, words: L10n) -> String? {
    var parts: [String] = []
    if perStage.captureUs > 0 {
        parts.append(words.telemetryCaptureMs(formatCompactMs(Double(perStage.captureUs) / 1000.0)))
    }
    if perStage.encodeUs > 0 {
        parts.append(words.telemetryEncodeMs(formatCompactMs(Double(perStage.encodeUs) / 1000.0)))
    }
    if perStage.clientDecodeUs > 0 {
        parts.append(words.telemetryDecodeMs(formatCompactMs(Double(perStage.clientDecodeUs) / 1000.0)))
    }
    if perStage.renderUs > 0 {
        parts.append(words.telemetryRenderMs(formatCompactMs(Double(perStage.renderUs) / 1000.0)))
    }
    return parts.isEmpty ? nil : parts.joined(separator: " · ")
}

private func fullHudHealthLine(_ perStage: ScreenTelemetrySnapshot, words: L10n) -> String? {
    var parts: [String] = []
    if perStage.framesDropped > 0 {
        parts.append(words.telemetryDroppedFrames(Int(clamping: perStage.framesDropped)))
    }
    if let soundStrat = perStage.soundStrategyActive {
        switch soundStrat {
        case .virtualSink: parts.append(words.virtualSound)
        case .loopbackShared: parts.append(words.sharedSpeakers)
        case .auto, .unknown: break
        }
    }
    return parts.isEmpty ? nil : parts.joined(separator: " · ")
}

private func displayStrategyLabel(_ strategy: ScreenDisplayStrategy, words: L10n) -> String {
    switch strategy {
    case .virtualDriverEncode, .virtualCapture: words.virtualDisplay
    case .physicalMirror: words.physicalMonitor
    case .auto, .unknown: words.auto
    }
}

private func telemetryCodecLine(_ telemetry: ScreenMediaTelemetry, words: L10n) -> String? {
    guard let codec = telemetry.codec else { return nil }
    let codecName = switch codec {
    case .h264: "H.264"
    case .hevc: "HEVC"
    case .av1: "AV1"
    case .pyrowave: "PyroWave"
    }
    guard let strategy = telemetry.captureStrategy else { return codecName }
    let strategyLabel = strategy == .virtual ? words.captureVirtual : words.captureMirror
    return "\(codecName) · \(strategyLabel)"
}

private func telemetryLatencyLine(_ telemetry: ScreenMediaTelemetry, words: L10n) -> String? {
    var parts: [String] = []
    if let latencyMs = telemetry.latencyMs, latencyMs > 0 {
        parts.append(words.latencyMs(latencyMs))
    }
    if let rttMs = telemetry.rttMs {
        parts.append(words.telemetryRttMs(formatCompactMs(rttMs)))
    }
    if let decodeMs = telemetry.decodeMs {
        parts.append(words.telemetryDecodeMs(formatCompactMs(decodeMs)))
    }
    guard !parts.isEmpty else { return nil }
    return parts.joined(separator: " · ")
}

private func telemetryNetworkAudioLine(_ telemetry: ScreenMediaTelemetry, words: L10n) -> String {
    let mbps = Double(telemetry.bitsPerSecond) / 1_000_000.0
    let mbpsText = words.telemetryMbps(String(format: "%.1f", locale: Locale.current, mbps))
    let lossText = words.telemetryLossPercent(String(format: "%.1f", locale: Locale.current, telemetry.lossPercent))
    let audioText: String = switch telemetry.audioState {
    case .soundOn: words.soundOn
    case .soundOff: words.soundOff
    case .soundElsewhere: words.soundElsewhere
    case .noSound: words.noSound
    }
    return "\(mbpsText) · \(lossText) · \(audioText)"
}

private func formatCompactMs(_ ms: Double) -> String {
    if ms >= 10.0 || ms.rounded() == ms {
        return String(format: "%.0f", locale: Locale.current, ms.rounded())
    }
    return String(format: "%.1f", locale: Locale.current, ms)
}
