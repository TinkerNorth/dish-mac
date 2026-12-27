// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.
//
// Zero-lock, zero-allocation atomic store for the canonical 14-field D-95
// `ScreenTelemetrySnapshot`. All hot-path writers (`mediaReceive`,
// `videoDecode`, Metal render) perform relaxed/release atomic word stores with
// zero mutex acquisitions and zero heap allocations.

import DishCore
import Foundation

/// Lock-free atomic telemetry backing store owned by one `ScreenMediaSession`.
final class ScreenTelemetryStore: Sendable {

    private let captureUsWord = AtomicWord.allocate(0)
    private let encodeUsWord = AtomicWord.allocate(0)
    private let hostQueueUsWord = AtomicWord.allocate(0)
    private let networkRttUsWord = AtomicWord.allocate(0)
    private let jitterUsWord = AtomicWord.allocate(0)
    private let clientDecodeUsWord = AtomicWord.allocate(0)
    private let clientPipelineUsWord = AtomicWord.allocate(0)
    private let fpsWord = AtomicWord.allocate(0)
    private let bitrateBpsWord = AtomicWord.allocate(0)
    private let lossPerMillionWord = AtomicWord.allocate(-1)
    private let framesDroppedWord = AtomicWord.allocate(0)
    private let codecWord = AtomicWord.allocate(0)
    private let hdr10Flag = AtomicBool(false)
    private let displayModeWord = AtomicWord.allocate(0)
    private let strategyActiveWord = AtomicWord.allocate(0)
    private let soundStrategyWord = AtomicWord.allocate(0)
    private let virtualRefreshHzWord = AtomicWord.allocate(0)
    private let softwareEncoderFlag = AtomicBool(false)

    init() {}

    deinit {
        captureUsWord.deallocate()
        encodeUsWord.deallocate()
        hostQueueUsWord.deallocate()
        networkRttUsWord.deallocate()
        jitterUsWord.deallocate()
        clientDecodeUsWord.deallocate()
        clientPipelineUsWord.deallocate()
        fpsWord.deallocate()
        bitrateBpsWord.deallocate()
        lossPerMillionWord.deallocate()
        framesDroppedWord.deallocate()
        codecWord.deallocate()
        displayModeWord.deallocate()
        strategyActiveWord.deallocate()
        soundStrategyWord.deallocate()
        virtualRefreshHzWord.deallocate()
    }

    func configureFromOffer(
        video: ScreenVideoStreamSpec?,
        audio: ScreenAudioStreamSpec?,
        telemetry: ScreenStreamTelemetryDto?
    ) {
        codecWord.store(Self.encodeCodec(video?.codec ?? telemetry?.codec))
        hdr10Flag.set(video?.isHdr10 == true || telemetry?.hdr == .hdr10)
        displayModeWord.store(Self.encodeDisplayStrategy(telemetry?.displayMode ?? video?.displayMode))
        strategyActiveWord.store(Self.encodeDisplayStrategy(telemetry?.strategyActive ?? video?.displayMode))
        soundStrategyWord.store(Self.encodeSoundStrategy(telemetry?.soundStrategyActive ?? audio?.soundStrategy))
        virtualRefreshHzWord.store(Int64(max(0, video?.virtualRefreshHz ?? 0)))
        softwareEncoderFlag.set(telemetry?.softwareEncoder ?? false)
    }

    func updateVideoTrack(_ video: ScreenVideoStreamSpec?) {
        codecWord.store(Self.encodeCodec(video?.codec))
        hdr10Flag.set(video?.isHdr10 ?? false)
        if let displayMode = video?.displayMode {
            displayModeWord.store(Self.encodeDisplayStrategy(displayMode))
        }
        virtualRefreshHzWord.store(Int64(max(0, video?.virtualRefreshHz ?? 0)))
    }

    func resetVideoStats() {
        captureUsWord.store(0)
        encodeUsWord.store(0)
        hostQueueUsWord.store(0)
        clientDecodeUsWord.store(0)
        clientPipelineUsWord.store(0)
        fpsWord.store(0)
        jitterUsWord.store(0)
    }

    /// Hot path (`mediaReceive`): record per-frame host capture/encode/queue
    /// timings and HDR10 flag with zero locks and zero allocations.
    func recordHostFrameTiming(capture10us: UInt16, encode10us: UInt16, captureAgeUs: UInt32, isHdr10: Bool) {
        let captureUs = Int(capture10us) * 10
        let encodeUs = Int(encode10us) * 10
        captureUsWord.store(Int64(captureUs))
        encodeUsWord.store(Int64(encodeUs))
        let hostQueueUs: Int = if captureAgeUs > 0, captureUs > 0 || encodeUs > 0 {
            max(0, Int(captureAgeUs) - captureUs - encodeUs)
        } else {
            0
        }
        hostQueueUsWord.store(Int64(hostQueueUs))
        hdr10Flag.set(isHdr10)
    }

    func recordNetworkRttUs(_ rttUs: UInt64) {
        networkRttUsWord.store(Int64(min(rttUs, UInt64(Int64.max))))
    }

    func recordJitterUs(_ jitterUs: Int) {
        jitterUsWord.store(Int64(max(0, jitterUs)))
    }

    func recordDecodeCompleted(decodeUs: Int, pipelineUs: Int) {
        clientDecodeUsWord.store(Int64(max(0, decodeUs)))
        clientPipelineUsWord.store(Int64(max(0, pipelineUs)))
    }

    func recordFrameDropped() {
        framesDroppedWord.fetchAddRelaxed(1)
    }

    func recordFps(_ fps: Int) {
        fpsWord.store(Int64(max(0, fps)))
    }

    func recordBitrateBps(_ bps: Int) {
        bitrateBpsWord.store(Int64(max(0, bps)))
    }

    func recordLossPerMillion(_ ppm: Int?) {
        lossPerMillionWord.store(ppm.map { Int64(max(0, $0)) } ?? -1)
    }

    /// Lock-free snapshot safe to call from any thread (`@MainActor`, HUD, tests).
    func snapshot(renderUs: Int = 0, encoderName: String? = nil) -> ScreenTelemetrySnapshot {
        let rawLoss = lossPerMillionWord.load()
        return ScreenTelemetrySnapshot(
            captureUs: Int(captureUsWord.load()),
            encodeUs: Int(encodeUsWord.load()),
            hostQueueUs: Int(hostQueueUsWord.load()),
            networkRttUs: Int(networkRttUsWord.load()),
            clientDecodeUs: Int(clientDecodeUsWord.load()),
            clientPipelineUs: Int(clientPipelineUsWord.load()),
            fps: Int(fpsWord.load()),
            bitrateBps: Int(bitrateBpsWord.load()),
            lossPerMillion: rawLoss >= 0 ? Int(rawLoss) : nil,
            codec: Self.decodeCodec(codecWord.load()),
            hdr: hdr10Flag.get() ? .hdr10 : .sdr,
            displayMode: Self.decodeDisplayStrategy(displayModeWord.load()),
            strategyActive: Self.decodeDisplayStrategy(strategyActiveWord.load()),
            soundStrategyActive: Self.decodeSoundStrategy(soundStrategyWord.load()),
            renderUs: max(0, renderUs),
            jitterUs: Int(jitterUsWord.load()),
            framesDropped: UInt64(bitPattern: framesDroppedWord.load()),
            virtualRefreshHz: Int(virtualRefreshHzWord.load()),
            encoderName: encoderName,
            softwareEncoder: softwareEncoderFlag.get()
        )
    }

    // MARK: - Lock-free enum word encodings

    private static func encodeCodec(_ codec: ScreenVideoCodec?) -> Int64 {
        switch codec {
        case nil: 0
        case .h264: 1
        case .hevc: 2
        case .av1: 3
        case .pyrowave: 4
        }
    }

    private static func decodeCodec(_ raw: Int64) -> ScreenVideoCodec? {
        switch raw {
        case 1: .h264
        case 2: .hevc
        case 3: .av1
        case 4: .pyrowave
        default: nil
        }
    }

    private static func encodeDisplayStrategy(_ strategy: ScreenDisplayStrategy?) -> Int64 {
        switch strategy {
        case nil, .unknown: 0
        case .auto: 1
        case .virtualDriverEncode: 2
        case .virtualCapture: 3
        case .physicalMirror: 4
        }
    }

    private static func decodeDisplayStrategy(_ raw: Int64) -> ScreenDisplayStrategy? {
        switch raw {
        case 1: .auto
        case 2: .virtualDriverEncode
        case 3: .virtualCapture
        case 4: .physicalMirror
        default: nil
        }
    }

    private static func encodeSoundStrategy(_ strategy: ScreenSoundStrategy?) -> Int64 {
        switch strategy {
        case nil, .unknown: 0
        case .auto: 1
        case .virtualSink: 2
        case .loopbackShared: 3
        }
    }

    private static func decodeSoundStrategy(_ raw: Int64) -> ScreenSoundStrategy? {
        switch raw {
        case 1: .auto
        case 2: .virtualSink
        case 3: .loopbackShared
        default: nil
        }
    }
}
