// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import Foundation

struct PcDetailHostPipelineState: Equatable {
    let label: String
    let value: String
    let softwareEncodingNote: String?
}

func detailHostPipelineState(
    access: ScreenAccessFacts,
    state: ScreenStateResponse?,
    words: L10n = .app
) -> PcDetailHostPipelineState? {
    let stream = state?.stream
    let telemetry = stream?.telemetry
    let pipeline = access.hostPipeline
    var parts: [String] = []
    if let displayText = hostPipelineDisplayText(
        strategy: telemetry?.displayMode
            ?? telemetry?.strategyActive
            ?? stream?.video?.displayMode
            ?? pipeline?.strategyActive
            ?? pipeline?.strategyConfigured,
        words: words
    ) {
        parts.append(displayText)
    }
    if let hdrText = hostPipelineDynamicRangeText(
        streamHdr: telemetry?.hdr ?? stream?.video?.hdr,
        pipeline: pipeline,
        words: words
    ) {
        parts.append(hdrText)
    }
    if let soundText = hostPipelineSoundText(
        strategy: telemetry?.soundStrategyActive
            ?? stream?.audio?.soundStrategy
            ?? pipeline?.soundStrategyActive
            ?? pipeline?.soundStrategyConfigured,
        words: words
    ) {
        parts.append(soundText)
    }
    let softwareEncoder = telemetry?.softwareEncoder ?? pipeline?.softwareEncoder ?? false
    guard !parts.isEmpty || softwareEncoder else { return nil }
    let summary = parts.isEmpty ? words.softwareEncoding : parts.joined(separator: " · ")
    return PcDetailHostPipelineState(
        label: words.hostPipelineLabel,
        value: summary,
        softwareEncodingNote: softwareEncoder ? words.usingSoftwareEncodingOnThePc : nil
    )
}

private func hostPipelineDisplayText(strategy: ScreenDisplayStrategy?, words: L10n) -> String? {
    switch strategy {
    case .virtualDriverEncode, .virtualCapture: words.virtualDisplay
    case .physicalMirror: words.physicalMonitor
    case .auto, .unknown, nil: nil
    }
}

private func hostPipelineDynamicRangeText(
    streamHdr: ScreenDynamicRange?,
    pipeline: HostPipelineCapabilities?,
    words: L10n
) -> String? {
    switch streamHdr {
    case .hdr10: return words.hdr10Label
    case .sdr: return words.sdrLabel
    case .unknown, nil: break
    }
    guard let pipeline else { return nil }
    switch pipeline.hdrMode {
    case .sdr:
        return words.sdrLabel
    case .hdr10:
        return pipeline.hdr10Supported == false ? words.sdrLabel : words.hdr10Label
    case .auto, .unknown, nil:
        guard let supported = pipeline.hdr10Supported else { return nil }
        return supported ? words.hdr10Label : words.sdrLabel
    }
}

private func hostPipelineSoundText(strategy: ScreenSoundStrategy?, words: L10n) -> String? {
    switch strategy {
    case .virtualSink: words.virtualSound
    case .loopbackShared: words.sharedSpeakers
    case .auto, .unknown, nil: nil
    }
}
