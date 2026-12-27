// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.
//
// Additive `GET /api/screen` `stream.telemetry` DTO and the canonical 14-field
// D-95 `ScreenTelemetrySnapshot` contract (`contracts/screen-telemetry.json`).

import Foundation

/// Additive `GET /api/screen` `stream.telemetry` DTO.
public struct ScreenStreamTelemetryDto: Decodable, Equatable, Hashable, Sendable {
    public var captureUs: Int
    public var encodeUs: Int
    public var hostQueueUs: Int
    public var networkRttUs: Int
    public var clientDecodeUs: Int
    public var clientPipelineUs: Int
    public var fps: Int
    public var bitrateBps: Int
    public var targetBitrateBps: Int
    public var lossPerMillion: Int?
    public var codec: ScreenVideoCodec?
    public var hdr: ScreenDynamicRange?
    public var displayMode: ScreenDisplayStrategy?
    public var strategyActive: ScreenDisplayStrategy?
    public var soundStrategyActive: ScreenSoundStrategy?
    public var encoderName: String?
    public var softwareEncoder: Bool

    public init(
        captureUs: Int = 0,
        encodeUs: Int = 0,
        hostQueueUs: Int = 0,
        networkRttUs: Int = 0,
        clientDecodeUs: Int = 0,
        clientPipelineUs: Int = 0,
        fps: Int = 0,
        bitrateBps: Int = 0,
        targetBitrateBps: Int = 0,
        lossPerMillion: Int? = nil,
        codec: ScreenVideoCodec? = nil,
        hdr: ScreenDynamicRange? = nil,
        displayMode: ScreenDisplayStrategy? = nil,
        strategyActive: ScreenDisplayStrategy? = nil,
        soundStrategyActive: ScreenSoundStrategy? = nil,
        encoderName: String? = nil,
        softwareEncoder: Bool = false
    ) {
        self.captureUs = captureUs
        self.encodeUs = encodeUs
        self.hostQueueUs = hostQueueUs
        self.networkRttUs = networkRttUs
        self.clientDecodeUs = clientDecodeUs
        self.clientPipelineUs = clientPipelineUs
        self.fps = fps
        self.bitrateBps = bitrateBps
        self.targetBitrateBps = targetBitrateBps
        self.lossPerMillion = lossPerMillion
        self.codec = codec
        self.hdr = hdr
        self.displayMode = displayMode
        self.strategyActive = strategyActive
        self.soundStrategyActive = soundStrategyActive
        self.encoderName = encoderName
        self.softwareEncoder = softwareEncoder
    }

    private enum CodingKeys: String, CodingKey {
        case captureUs, encodeUs, hostQueueUs, networkRttUs, clientDecodeUs, clientPipelineUs
        case fps, bitrateBps, targetBitrateBps, lossPerMillion
        case codec, hdr, displayMode, strategyActive, soundStrategyActive
        case encoderName, softwareEncoder
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        captureUs = try container.decodeIfPresent(Int.self, forKey: .captureUs) ?? 0
        encodeUs = try container.decodeIfPresent(Int.self, forKey: .encodeUs) ?? 0
        hostQueueUs = try container.decodeIfPresent(Int.self, forKey: .hostQueueUs) ?? 0
        networkRttUs = try container.decodeIfPresent(Int.self, forKey: .networkRttUs) ?? 0
        clientDecodeUs = try container.decodeIfPresent(Int.self, forKey: .clientDecodeUs) ?? 0
        clientPipelineUs = try container.decodeIfPresent(Int.self, forKey: .clientPipelineUs) ?? 0
        fps = try container.decodeIfPresent(Int.self, forKey: .fps) ?? 0
        bitrateBps = try container.decodeIfPresent(Int.self, forKey: .bitrateBps) ?? 0
        targetBitrateBps = try container.decodeIfPresent(Int.self, forKey: .targetBitrateBps) ?? 0
        lossPerMillion = try container.decodeIfPresent(Int.self, forKey: .lossPerMillion)
        let rawCodec = try container.decodeIfPresent(String.self, forKey: .codec)
        codec = rawCodec.flatMap(ScreenVideoCodec.init(rawValue:))
        hdr = try container.decodeIfPresent(ScreenDynamicRange.self, forKey: .hdr)
        displayMode = try container.decodeIfPresent(ScreenDisplayStrategy.self, forKey: .displayMode)
        strategyActive = try container.decodeIfPresent(ScreenDisplayStrategy.self, forKey: .strategyActive)
        soundStrategyActive = try container.decodeIfPresent(ScreenSoundStrategy.self, forKey: .soundStrategyActive)
        let rawEncoder = try container.decodeIfPresent(String.self, forKey: .encoderName)
        encoderName = (rawEncoder?.isEmpty ?? true) ? nil : rawEncoder
        softwareEncoder = try container.decodeIfPresent(Bool.self, forKey: .softwareEncoder) ?? false
    }
}

/// Canonical 14-field D-95 per-stage telemetry snapshot read lock-free from
/// `ScreenMediaSession` / `ScreenCoordinator` (`contracts/screen-telemetry.json`).
/// Unmeasured integer stages are `0` (and `lossPerMillion` is `nil`).
public struct ScreenTelemetrySnapshot: Equatable, Sendable {
    public var captureUs: Int
    public var encodeUs: Int
    public var hostQueueUs: Int
    public var networkRttUs: Int
    public var clientDecodeUs: Int
    public var clientPipelineUs: Int
    public var fps: Int
    public var bitrateBps: Int
    public var lossPerMillion: Int?
    public var codec: ScreenVideoCodec?
    public var hdr: ScreenDynamicRange
    public var displayMode: ScreenDisplayStrategy?
    public var strategyActive: ScreenDisplayStrategy?
    public var soundStrategyActive: ScreenSoundStrategy?

    /// Local Metal render pass duration in microseconds (0 = unmeasured).
    public var renderUs: Int
    /// RFC 3550 inter-arrival jitter estimate in microseconds (0 = unmeasured).
    public var jitterUs: Int
    public var framesDropped: UInt64
    public var virtualRefreshHz: Int
    public var encoderName: String?
    public var softwareEncoder: Bool

    public init(
        captureUs: Int = 0,
        encodeUs: Int = 0,
        hostQueueUs: Int = 0,
        networkRttUs: Int = 0,
        clientDecodeUs: Int = 0,
        clientPipelineUs: Int = 0,
        fps: Int = 0,
        bitrateBps: Int = 0,
        lossPerMillion: Int? = nil,
        codec: ScreenVideoCodec? = nil,
        hdr: ScreenDynamicRange = .sdr,
        displayMode: ScreenDisplayStrategy? = nil,
        strategyActive: ScreenDisplayStrategy? = nil,
        soundStrategyActive: ScreenSoundStrategy? = nil,
        renderUs: Int = 0,
        jitterUs: Int = 0,
        framesDropped: UInt64 = 0,
        virtualRefreshHz: Int = 0,
        encoderName: String? = nil,
        softwareEncoder: Bool = false
    ) {
        self.captureUs = captureUs
        self.encodeUs = encodeUs
        self.hostQueueUs = hostQueueUs
        self.networkRttUs = networkRttUs
        self.clientDecodeUs = clientDecodeUs
        self.clientPipelineUs = clientPipelineUs
        self.fps = fps
        self.bitrateBps = bitrateBps
        self.lossPerMillion = lossPerMillion
        self.codec = codec
        self.hdr = hdr
        self.displayMode = displayMode
        self.strategyActive = strategyActive
        self.soundStrategyActive = soundStrategyActive
        self.renderUs = renderUs
        self.jitterUs = jitterUs
        self.framesDropped = framesDropped
        self.virtualRefreshHz = virtualRefreshHz
        self.encoderName = encoderName
        self.softwareEncoder = softwareEncoder
    }

    public var hdrActive: Bool {
        hdr == .hdr10
    }

    public var rttMs: Double? {
        networkRttUs > 0 ? Double(networkRttUs) / 1000.0 : nil
    }

    public var jitterMs: Double? {
        jitterUs > 0 ? Double(jitterUs) / 1000.0 : nil
    }

    public var lossPct: Double? {
        lossPerMillion.map { Double($0) / 10000.0 }
    }

    public var bitrateKbps: Int {
        bitrateBps / 1000
    }
}
