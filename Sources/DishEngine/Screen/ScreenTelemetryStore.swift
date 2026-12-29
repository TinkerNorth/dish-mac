// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.
//
// Zero-lock, zero-allocation atomic store for both the canonical 14-field D-95
// `ScreenTelemetrySnapshot` and the live HUD `ScreenMediaTelemetry` snapshot.
// All hot-path writers (`mediaReceive`, `videoDecode`, Metal render) perform
// relaxed/release atomic word stores with zero mutex acquisitions and zero
// heap allocations.

import DishCore

/// Inline value container for the 14-field per-stage D-95 telemetry atomics.
struct StageTelemetryAtomics: Sendable {
    let captureUsWord = AtomicWord.allocate(0)
    let encodeUsWord = AtomicWord.allocate(0)
    let hostQueueUsWord = AtomicWord.allocate(0)
    let networkRttUsWord = AtomicWord.allocate(0)
    let jitterUsWord = AtomicWord.allocate(0)
    let clientDecodeUsWord = AtomicWord.allocate(0)
    let clientPipelineUsWord = AtomicWord.allocate(0)
    let fpsWord = AtomicWord.allocate(0)
    let bitrateBpsWord = AtomicWord.allocate(0)
    let lossPerMillionWord = AtomicWord.allocate(-1)
    let framesDroppedWord = AtomicWord.allocate(0)
    let codecWord = AtomicWord.allocate(0)
    let hdr10Flag = AtomicBool(false)
    let displayModeWord = AtomicWord.allocate(0)
    let strategyActiveWord = AtomicWord.allocate(0)
    let soundStrategyWord = AtomicWord.allocate(0)
    let virtualRefreshHzWord = AtomicWord.allocate(0)
    let softwareEncoderFlag = AtomicBool(false)

    func deallocate() {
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
}

/// Inline value container for HUD and link-health atomics consolidated out of
/// `ScreenMediaSession` (eliminating duplicate atomic words and `deinit` frees).
struct MediaHudTelemetryAtomics: Sendable {
    let widthWord = AtomicWord.allocate(0)
    let heightWord = AtomicWord.allocate(0)
    let latencyMsWord = AtomicWord.allocate(-1)
    let decodeTenthsMsWord = AtomicWord.allocate(-1)
    let rttTenthsMsWord = AtomicWord.allocate(-1)
    let hudBitsPerSecondWord = AtomicWord.allocate(0)
    let lossTenthsPercentWord = AtomicWord.allocate(0)
    let captureStrategyWord = AtomicWord.allocate(0)
    let stalledFlag = AtomicBool(false)
    let captureBlockedFlag = AtomicBool(false)
    let firstPictureFlag = AtomicBool(false)
    let acceptedDatagramsWord = AtomicWord.allocate(0)
    let reportsSentWord = AtomicWord.allocate(0)

    func deallocate() {
        widthWord.deallocate()
        heightWord.deallocate()
        latencyMsWord.deallocate()
        decodeTenthsMsWord.deallocate()
        rttTenthsMsWord.deallocate()
        hudBitsPerSecondWord.deallocate()
        lossTenthsPercentWord.deallocate()
        captureStrategyWord.deallocate()
        acceptedDatagramsWord.deallocate()
        reportsSentWord.deallocate()
    }
}

/// Lock-free atomic telemetry backing store owned by one `ScreenMediaSession`.
final class ScreenTelemetryStore: Sendable {

    private let stage = StageTelemetryAtomics()
    private let hud = MediaHudTelemetryAtomics()

    init() {}

    deinit {
        stage.deallocate()
        hud.deallocate()
    }

    func configureFromOffer(
        video: ScreenVideoStreamSpec?,
        audio: ScreenAudioStreamSpec?,
        telemetry: ScreenStreamTelemetryDto?,
        captureStrategy: ScreenCaptureStrategy? = nil
    ) {
        stage.codecWord.store(Self.encodeCodec(video?.codec ?? telemetry?.codec))
        stage.hdr10Flag.set(video?.isHdr10 == true || telemetry?.hdr == .hdr10)
        stage.displayModeWord.store(Self.encodeDisplayStrategy(telemetry?.displayMode ?? video?.displayMode))
        stage.strategyActiveWord.store(Self.encodeDisplayStrategy(telemetry?.strategyActive ?? video?.displayMode))
        stage.soundStrategyWord.store(Self.encodeSoundStrategy(telemetry?.soundStrategyActive ?? audio?.soundStrategy))
        stage.virtualRefreshHzWord.store(Int64(max(0, video?.virtualRefreshHz ?? 0)))
        stage.softwareEncoderFlag.set(telemetry?.softwareEncoder ?? false)
        hud.widthWord.store(Int64(video?.width ?? 0))
        hud.heightWord.store(Int64(video?.height ?? 0))
        hud.captureStrategyWord.store(Self.encodeCaptureStrategy(captureStrategy))
    }

    func updateVideoTrack(_ video: ScreenVideoStreamSpec?) {
        stage.codecWord.store(Self.encodeCodec(video?.codec))
        stage.hdr10Flag.set(video?.isHdr10 ?? false)
        if let displayMode = video?.displayMode {
            stage.displayModeWord.store(Self.encodeDisplayStrategy(displayMode))
        }
        stage.virtualRefreshHzWord.store(Int64(max(0, video?.virtualRefreshHz ?? 0)))
        hud.widthWord.store(Int64(video?.width ?? 0))
        hud.heightWord.store(Int64(video?.height ?? 0))
    }

    func resetVideoStats() {
        stage.captureUsWord.store(0)
        stage.encodeUsWord.store(0)
        stage.hostQueueUsWord.store(0)
        stage.clientDecodeUsWord.store(0)
        stage.clientPipelineUsWord.store(0)
        stage.fpsWord.store(0)
        stage.jitterUsWord.store(0)
        hud.captureBlockedFlag.set(false)
        hud.firstPictureFlag.set(false)
        hud.latencyMsWord.store(-1)
        hud.decodeTenthsMsWord.store(-1)
        hud.lossTenthsPercentWord.store(0)
    }

    /// Hot path (`mediaReceive`): record per-frame host capture/encode/queue
    /// timings and HDR10 flag with zero locks and zero allocations.
    func recordHostFrameTiming(capture10us: UInt16, encode10us: UInt16, captureAgeUs: UInt32, isHdr10: Bool) {
        let captureUs = Int(capture10us) * 10
        let encodeUs = Int(encode10us) * 10
        stage.captureUsWord.store(Int64(captureUs))
        stage.encodeUsWord.store(Int64(encodeUs))
        let hostQueueUs: Int = if captureAgeUs > 0, captureUs > 0 || encodeUs > 0 {
            max(0, Int(captureAgeUs) - captureUs - encodeUs)
        } else {
            0
        }
        stage.hostQueueUsWord.store(Int64(hostQueueUs))
        stage.hdr10Flag.set(isHdr10)
    }

    func recordDimensions(width: Int, height: Int) {
        hud.widthWord.store(Int64(width))
        hud.heightWord.store(Int64(height))
    }

    func recordCodec(_ codec: ScreenVideoCodec?) {
        stage.codecWord.store(Self.encodeCodec(codec))
    }

    func recordCaptureStrategy(_ strategy: ScreenCaptureStrategy?) {
        hud.captureStrategyWord.store(Self.encodeCaptureStrategy(strategy))
    }

    func recordNetworkRttUs(_ rttUs: UInt64) {
        stage.networkRttUsWord.store(Int64(min(rttUs, UInt64(Int64.max))))
    }

    func recordRttTenthsMs(_ tenths: Int64) {
        hud.rttTenthsMsWord.store(tenths)
    }

    func recordLatencyMs(_ ms: Int) {
        hud.latencyMsWord.store(Int64(ms))
    }

    func recordDecodeTenthsMs(_ tenths: Int64) {
        hud.decodeTenthsMsWord.store(tenths)
    }

    func recordJitterUs(_ jitterUs: Int) {
        stage.jitterUsWord.store(Int64(max(0, jitterUs)))
    }

    func recordDecodeCompleted(decodeUs: Int, pipelineUs: Int) {
        stage.clientDecodeUsWord.store(Int64(max(0, decodeUs)))
        stage.clientPipelineUsWord.store(Int64(max(0, pipelineUs)))
    }

    func recordFrameDropped() {
        stage.framesDroppedWord.fetchAddRelaxed(1)
    }

    func recordFps(_ fps: Int) {
        stage.fpsWord.store(Int64(max(0, fps)))
    }

    func recordBitrateBps(_ bps: Int) {
        stage.bitrateBpsWord.store(Int64(max(0, bps)))
    }

    func recordHudBitrateBps(_ bps: UInt64) {
        hud.hudBitsPerSecondWord.store(Int64(bitPattern: bps))
    }

    func recordLossPerMillion(_ ppm: Int?) {
        stage.lossPerMillionWord.store(ppm.map { Int64(max(0, $0)) } ?? -1)
    }

    func recordLossTenthsPercent(_ tenths: Int64) {
        hud.lossTenthsPercentWord.store(tenths)
    }

    func setStalled(_ stalled: Bool) {
        hud.stalledFlag.set(stalled)
    }

    func setCaptureBlocked(_ blocked: Bool) {
        hud.captureBlockedFlag.set(blocked)
    }

    func markFirstPicture() {
        hud.firstPictureFlag.set(true)
    }

    func incrementAcceptedDatagrams() {
        hud.acceptedDatagramsWord.fetchAddRelaxed(1)
    }

    func incrementReportsSent() {
        hud.reportsSentWord.fetchAddRelaxed(1)
    }

    /// Lock-free snapshot safe to call from any thread (`@MainActor`, HUD, tests).
    func snapshot(renderUs: Int = 0, encoderName: String? = nil) -> ScreenTelemetrySnapshot {
        let rawLoss = stage.lossPerMillionWord.load()
        return ScreenTelemetrySnapshot(
            captureUs: Int(stage.captureUsWord.load()),
            encodeUs: Int(stage.encodeUsWord.load()),
            hostQueueUs: Int(stage.hostQueueUsWord.load()),
            networkRttUs: Int(stage.networkRttUsWord.load()),
            clientDecodeUs: Int(stage.clientDecodeUsWord.load()),
            clientPipelineUs: Int(stage.clientPipelineUsWord.load()),
            fps: Int(stage.fpsWord.load()),
            bitrateBps: Int(stage.bitrateBpsWord.load()),
            lossPerMillion: rawLoss >= 0 ? Int(rawLoss) : nil,
            codec: Self.decodeCodec(stage.codecWord.load()),
            hdr: stage.hdr10Flag.get() ? .hdr10 : .sdr,
            displayMode: Self.decodeDisplayStrategy(stage.displayModeWord.load()),
            strategyActive: Self.decodeDisplayStrategy(stage.strategyActiveWord.load()),
            soundStrategyActive: Self.decodeSoundStrategy(stage.soundStrategyWord.load()),
            renderUs: max(0, renderUs),
            jitterUs: Int(stage.jitterUsWord.load()),
            framesDropped: UInt64(bitPattern: stage.framesDroppedWord.load()),
            virtualRefreshHz: Int(stage.virtualRefreshHzWord.load()),
            encoderName: encoderName,
            softwareEncoder: stage.softwareEncoderFlag.get()
        )
    }

    /// Lock-free live HUD telemetry snapshot pairing acquire of `firstPictureFlag`
    /// with release at the end of `applyDecodedFrame`.
    func mediaTelemetrySnapshot(
        audioState: ScreenTelemetryAudioState,
        audioHealth: ScreenAudioHealthSnapshot
    ) -> ScreenMediaTelemetry {
        let hasFirstPicture = hud.firstPictureFlag.get()
        let rawLatency = hud.latencyMsWord.load()
        let rawDecode = hud.decodeTenthsMsWord.load()
        let rawRtt = hud.rttTenthsMsWord.load()
        return ScreenMediaTelemetry(
            width: Int(hud.widthWord.load()),
            height: Int(hud.heightWord.load()),
            fps: Int(stage.fpsWord.load()),
            latencyMs: rawLatency >= 0 ? Int(rawLatency) : nil,
            decodeMs: rawDecode >= 0 ? Double(rawDecode) / 10.0 : nil,
            rttMs: rawRtt >= 0 ? Double(rawRtt) / 10.0 : nil,
            bitsPerSecond: UInt64(bitPattern: hud.hudBitsPerSecondWord.load()),
            lossPercent: Double(hud.lossTenthsPercentWord.load()) / 10.0,
            codec: Self.decodeCodec(stage.codecWord.load()),
            captureStrategy: Self.decodeCaptureStrategy(hud.captureStrategyWord.load()),
            audioState: audioState,
            isStalled: hud.stalledFlag.get(),
            isCaptureBlocked: hud.captureBlockedFlag.get(),
            hasFirstPicture: hasFirstPicture,
            acceptedDatagrams: UInt64(bitPattern: hud.acceptedDatagramsWord.load()),
            reportsSent: UInt64(bitPattern: hud.reportsSentWord.load()),
            audioHealth: audioHealth
        )
    }
}

private extension ScreenTelemetryStore {

    static func encodeCodec(_ codec: ScreenVideoCodec?) -> Int64 {
        switch codec {
        case nil: 0
        case .h264: 1
        case .hevc: 2
        case .av1: 3
        case .pyrowave: 4
        }
    }

    static func decodeCodec(_ raw: Int64) -> ScreenVideoCodec? {
        switch raw {
        case 1: .h264
        case 2: .hevc
        case 3: .av1
        case 4: .pyrowave
        default: nil
        }
    }

    static func encodeCaptureStrategy(_ strategy: ScreenCaptureStrategy?) -> Int64 {
        switch strategy {
        case nil: 0
        case .virtual: 1
        case .mirror: 2
        }
    }

    static func decodeCaptureStrategy(_ raw: Int64) -> ScreenCaptureStrategy? {
        switch raw {
        case 1: .virtual
        case 2: .mirror
        default: nil
        }
    }

    static func encodeDisplayStrategy(_ strategy: ScreenDisplayStrategy?) -> Int64 {
        switch strategy {
        case nil, .unknown: 0
        case .auto: 1
        case .virtualDriverEncode: 2
        case .virtualCapture: 3
        case .physicalMirror: 4
        }
    }

    static func decodeDisplayStrategy(_ raw: Int64) -> ScreenDisplayStrategy? {
        switch raw {
        case 1: .auto
        case 2: .virtualDriverEncode
        case 3: .virtualCapture
        case 4: .physicalMirror
        default: nil
        }
    }

    static func encodeSoundStrategy(_ strategy: ScreenSoundStrategy?) -> Int64 {
        switch strategy {
        case nil, .unknown: 0
        case .auto: 1
        case .virtualSink: 2
        case .loopbackShared: 3
        }
    }

    static func decodeSoundStrategy(_ raw: Int64) -> ScreenSoundStrategy? {
        switch raw {
        case 1: .auto
        case 2: .virtualSink
        case 3: .loopbackShared
        default: nil
        }
    }
}
