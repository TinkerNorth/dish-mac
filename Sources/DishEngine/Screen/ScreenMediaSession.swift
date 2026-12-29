// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.
//
// Zero-lock protocol-6/7/8 UDP media-lane session: runs PING/PONG, PROBE_ACK,
// AEAD + ReplayWindow, Cauchy RS FrameStore, DecoderLoad, PathBehindTracker,
// VideoToolboxDecoder dispatch, 5 ms Opus ScreenAudioPlayer dispatch, REPORT
// pacing, IDLE captureBlocked detection, and END handling on `mediaReceive`.

import CryptoKit
import Darwin
import DishCore
import Foundation

/// Audio route state shown inside the D-96 Live Telemetry HUD.
package enum ScreenTelemetryAudioState: Equatable, Hashable, Sendable {
    case soundOn
    case soundOff
    case soundElsewhere
    case noSound
}

/// Live telemetry snapshot read lock-free by `@MainActor` UI/coordinator code.
package struct ScreenMediaTelemetry: Equatable, Sendable {
    package var width: Int
    package var height: Int
    package var fps: Int
    package var latencyMs: Int?
    package var decodeMs: Double?
    package var rttMs: Double?
    package var bitsPerSecond: UInt64
    package var lossPercent: Double
    package var codec: ScreenVideoCodec?
    package var captureStrategy: ScreenCaptureStrategy?
    package var audioState: ScreenTelemetryAudioState
    package var isStalled: Bool
    package var isCaptureBlocked: Bool
    package var hasFirstPicture: Bool
    package var acceptedDatagrams: UInt64
    package var reportsSent: UInt64
    package var audioHealth: ScreenAudioHealthSnapshot

    package init(
        width: Int = 0,
        height: Int = 0,
        fps: Int = 0,
        latencyMs: Int? = nil,
        decodeMs: Double? = nil,
        rttMs: Double? = nil,
        bitsPerSecond: UInt64 = 0,
        lossPercent: Double = 0,
        codec: ScreenVideoCodec? = nil,
        captureStrategy: ScreenCaptureStrategy? = nil,
        audioState: ScreenTelemetryAudioState = .noSound,
        isStalled: Bool = false,
        isCaptureBlocked: Bool = false,
        hasFirstPicture: Bool = false,
        acceptedDatagrams: UInt64 = 0,
        reportsSent: UInt64 = 0,
        audioHealth: ScreenAudioHealthSnapshot = ScreenAudioHealthSnapshot()
    ) {
        self.width = width
        self.height = height
        self.fps = fps
        self.latencyMs = latencyMs
        self.decodeMs = decodeMs
        self.rttMs = rttMs
        self.bitsPerSecond = bitsPerSecond
        self.lossPercent = lossPercent
        self.codec = codec
        self.captureStrategy = captureStrategy
        self.audioState = audioState
        self.isStalled = isStalled
        self.isCaptureBlocked = isCaptureBlocked
        self.hasFirstPicture = hasFirstPicture
        self.acceptedDatagrams = acceptedDatagrams
        self.reportsSent = reportsSent
        self.audioHealth = audioHealth
    }
}

/// Callback hooks emitted out of `ScreenMediaSession` (caller hops to `@MainActor`).
struct ScreenMediaCallbacks: Sendable {
    var onEnded: @Sendable (ScreenEndReason) -> Void = { _ in }
    var onNeedsRestRefresh: @Sendable () -> Void = {}
    var onAudioOutputLost: @Sendable () -> Void = {}
    var onFatalDecoderError: @Sendable () -> Void = {}
}

/// Immutable transport and crypto configuration for one `ScreenMediaSession`.
struct MediaSessionTransportConfig: Sendable {
    let destination: sockaddr_in
    let clientToHostKey: SymmetricKey
    let hostToClientKey: SymmetricKey
    let aead: MediaAead
    let reportEveryFrames: Int
    let maxFrameBytes: Int
    let callbacks: ScreenMediaCallbacks
    let audioPlayerFactory: (@Sendable (Int) -> ScreenAudioPlayer)?

    static func deriveKeyPair(
        pairingKeyData: Data,
        streamSalt: Data,
        viewerSalt: Data,
        streamId: UInt32
    ) -> (up: SymmetricKey, down: SymmetricKey) {
        (
            MediaCrypto.deriveMediaKey(
                pairingKey: pairingKeyData,
                streamSalt: streamSalt,
                viewerSalt: viewerSalt,
                streamId: streamId,
                direction: .up
            ),
            MediaCrypto.deriveMediaKey(
                pairingKey: pairingKeyData,
                streamSalt: streamSalt,
                viewerSalt: viewerSalt,
                streamId: streamId,
                direction: .down
            )
        )
    }
}

/// Single-thread media pipeline state owned exclusively by `ThreadRole.mediaReceive`
/// while active (and by the caller before `start()` / after `socket.stopLoop()`).
struct MediaLoopPipeline {
    var videoDecoder: VideoToolboxDecoder?
    var replay = ReplayWindow()
    var frameStore: SimdFrameReassembler
    var cursorAssembler = ScreenCursorAssembler()
    var decoderLoad = DecoderLoad()
    var pathBehind = PathBehindTracker()
    var streamClock = StreamClock()

    init(maxFrameBytes: Int) {
        frameStore = SimdFrameReassembler(maxFrameBytes: maxFrameBytes)
    }
}

/// One active protocol-6/7/8 media-lane stream over an existing bound `MediaUdpSocket`.
final class ScreenMediaSession: MediaSocketDelegate, @unchecked Sendable {

    let streamId: UInt32
    let createdAtUs: UInt64
    let frameMailbox: ScreenFrameMailbox
    let socket: MediaUdpSocket
    let audioPlayer: ScreenAudioPlayer
    let config: MediaSessionTransportConfig
    let completions = DecodeCompletionRing()
    let trackConfigMailbox = Mailbox<MediaTrackConfig>()
    let telemetryStore = ScreenTelemetryStore()

    let activeFlag = AtomicBool(false)
    let endedNotified = AtomicBool(false)
    let hasVideoFlag: AtomicBool
    let localAudioMutedFlag = AtomicBool(false)

    // Inline thread-owned state (ZERO extra locks, ZERO extra heap allocations).
    var wire: MediaWireState
    var metrics = MediaTelemetryAccumulator()
    var pipeline: MediaLoopPipeline

    var hasVideo: Bool {
        hasVideoFlag.get()
    }

    var videoDecoder: VideoToolboxDecoder? {
        pipeline.videoDecoder
    }

    var frameStore: SimdFrameReassembler {
        pipeline.frameStore
    }

    private static let lifecycleQueueKey = DispatchSpecificKey<UInt8>()
    private static let lifecycleQueue: DispatchQueue = {
        let queue = DispatchQueue(label: "dish.screen.sessionLifecycle", qos: .userInitiated, autoreleaseFrequency: .workItem)
        queue.setSpecific(key: lifecycleQueueKey, value: 1)
        return queue
    }()

    init?(
        offer: ScreenStreamOffer,
        hostAddress: String,
        pairingKeyData: Data,
        viewerSalt: Data,
        socket: MediaUdpSocket,
        frameMailbox: ScreenFrameMailbox = ScreenFrameMailbox(),
        audioPlayerFactory: (@Sendable (Int) -> ScreenAudioPlayer)? = nil,
        callbacks: ScreenMediaCallbacks = ScreenMediaCallbacks()
    ) {
        guard let dest = MediaUdpSocket.resolveIPv4(host: hostAddress, port: offer.port),
              let streamSalt = hexToBytes(offer.salt),
              streamSalt.count == ScreenMediaConstants.saltBytes,
              viewerSalt.count == ScreenMediaConstants.saltBytes else
        {
            return nil
        }

        let keys = MediaSessionTransportConfig.deriveKeyPair(
            pairingKeyData: pairingKeyData,
            streamSalt: streamSalt,
            viewerSalt: viewerSalt,
            streamId: offer.id
        )
        let nowUs = MediaUdpSocket.monotonicNowUs()
        let initialAudioChannels = offer.audio?.channels ?? ScreenMediaConstants.audioChannels
        streamId = offer.id
        createdAtUs = nowUs
        self.frameMailbox = frameMailbox
        self.socket = socket
        // ERR-WIRE-16: always pre-create ONE persistent ScreenAudioPlayer off mediaReceive.
        audioPlayer = Self.makeAudioPlayer(channels: initialAudioChannels, factory: audioPlayerFactory, localMuted: false)
        config = MediaSessionTransportConfig(
            destination: dest,
            clientToHostKey: keys.up,
            hostToClientKey: keys.down,
            aead: offer.aead,
            reportEveryFrames: max(1, offer.reportEveryFrames),
            maxFrameBytes: offer.maxFrameBytes,
            callbacks: callbacks,
            audioPlayerFactory: audioPlayerFactory
        )
        hasVideoFlag = AtomicBool(offer.video != nil)
        wire = MediaWireState(
            createdAtUs: nowUs,
            video: offer.video,
            audioActive: offer.audio != nil,
            audioChannels: initialAudioChannels
        )
        pipeline = MediaLoopPipeline(maxFrameBytes: offer.maxFrameBytes)
        telemetryStore.configureFromOffer(
            video: offer.video,
            audio: offer.audio,
            telemetry: offer.telemetry,
            captureStrategy: offer.captureStrategy
        )
        configureVideoDecoder(offer: offer, socket: socket)
    }

    deinit {
        stop()
    }

    func makeAudioPlayer(channels: Int) -> ScreenAudioPlayer {
        Self.makeAudioPlayer(channels: channels, factory: config.audioPlayerFactory, localMuted: localAudioMutedFlag.get())
    }

    private static func makeAudioPlayer(
        channels: Int,
        factory: (@Sendable (Int) -> ScreenAudioPlayer)?,
        localMuted: Bool
    ) -> ScreenAudioPlayer {
        let player = factory?(channels) ?? ScreenAudioPlayer(channels: channels)
        player.setLocalMuted(localMuted)
        return player
    }

    func setLocalAudioMuted(_ muted: Bool) {
        localAudioMutedFlag.set(muted)
        audioPlayer.setLocalMuted(muted)
    }

    func audioHealthSnapshot() -> ScreenAudioHealthSnapshot {
        audioPlayer.healthSnapshot()
    }

    func telemetrySnapshot(audioState: ScreenTelemetryAudioState = .noSound) -> ScreenMediaTelemetry {
        telemetryStore.mediaTelemetrySnapshot(audioState: audioState, audioHealth: audioHealthSnapshot())
    }

    func perStageTelemetrySnapshot(encoderName: String? = nil) -> ScreenTelemetrySnapshot {
        telemetryStore.snapshot(renderUs: frameMailbox.lastRenderUs, encoderName: encoderName)
    }

    func start() {
        guard !activeFlag.getAndSet(true) else { return }
        runOnLifecycleSync { startOnLifecycleQueue() }
    }

    func startAsync() {
        guard !activeFlag.getAndSet(true) else { return }
        Self.lifecycleQueue.async { [self] in
            guard activeFlag.get() else { return }
            startOnLifecycleQueue()
        }
    }

    func updateTracks(
        video: ScreenVideoStreamSpec?,
        audioEnabled: Bool,
        audioChannels: Int = ScreenMediaConstants.audioChannels,
        captureStrategy: ScreenCaptureStrategy? = nil
    ) {
        hasVideoFlag.set(video != nil)
        trackConfigMailbox.post(MediaTrackConfig(
            videoUpdate: .replace(video),
            audioEnabled: audioEnabled,
            audioChannels: audioChannels,
            captureStrategy: captureStrategy
        ))
        socket.wake()
    }

    func updateAudioTrack(enabled: Bool, channels: Int) {
        trackConfigMailbox.post(MediaTrackConfig(
            videoUpdate: .unchanged,
            audioEnabled: enabled,
            audioChannels: channels
        ))
        socket.wake()
    }

    func updateMultiStreamTracks(
        video: MultiStreamEntryDto?,
        requestedChroma: ScreenChromaSubsampling? = nil,
        audioEnabled: Bool,
        audioChannels: Int
    ) {
        let videoUpdate: MediaVideoTrackUpdate = if let video, video.width > 0 || video.height > 0 || video.fps > 0 {
            .merge(
                codec: video.codec.flatMap(ScreenVideoCodec.init(rawValue:)),
                width: video.width,
                height: video.height,
                fps: max(30, video.fps),
                chroma: requestedChroma
            )
        } else {
            .unchanged
        }
        trackConfigMailbox.post(MediaTrackConfig(
            videoUpdate: videoUpdate,
            audioEnabled: audioEnabled,
            audioChannels: audioChannels
        ))
        socket.wake()
    }

    static func mergeVideoSpec(
        existing: ScreenVideoStreamSpec?,
        codec: ScreenVideoCodec?,
        width: Int,
        height: Int,
        fps: Int,
        chroma: ScreenChromaSubsampling? = nil
    ) -> ScreenVideoStreamSpec {
        MediaTrackConfig.mergeVideoSpec(
            existing: existing,
            codec: codec,
            width: width,
            height: height,
            fps: fps,
            chroma: chroma
        )
    }

    func stop() {
        guard activeFlag.getAndSet(false) else { return }
        socket.requestStop()
        runOnLifecycleSync { finishStopOnLifecycleQueue() }
    }

    func stopAsync(then after: (@Sendable () -> Void)? = nil) {
        frameMailbox.clear()
        guard activeFlag.getAndSet(false) else {
            if let after {
                Self.lifecycleQueue.async(execute: after)
            }
            return
        }
        socket.requestStop()
        Self.lifecycleQueue.async { [self] in
            finishStopOnLifecycleQueue()
            after?()
        }
    }

    static func closeSocketAsync(_ socket: MediaUdpSocket) {
        socket.requestStop()
        lifecycleQueue.async { socket.close() }
    }

    private func configureVideoDecoder(offer: ScreenStreamOffer, socket: MediaUdpSocket) {
        if let video = offer.video {
            let wakeSocket = socket
            pipeline.videoDecoder = VideoToolboxDecoder(
                codec: video.codec,
                initialHdr10: video.isHdr10,
                initialChroma444: video.chroma == .yuv444,
                frameMailbox: frameMailbox,
                completions: completions,
                onEventReady: { wakeSocket.wake() }
            )
        }
    }

    private func runOnLifecycleSync(_ body: () -> Void) {
        if DispatchQueue.getSpecific(key: Self.lifecycleQueueKey) != nil {
            body()
        } else {
            Self.lifecycleQueue.sync(execute: body)
        }
    }

    private func startOnLifecycleQueue() {
        if wire.audioActiveOnLoop {
            wire.audioActiveOnLoop = audioPlayer.start(onOutputLost: config.callbacks.onAudioOutputLost)
        }
        socket.start(delegate: self)
        socket.wake()
    }

    private func finishStopOnLifecycleQueue() {
        socket.stopLoop()
        wire.audioActiveOnLoop = false
        audioPlayer.stop()
        pipeline.videoDecoder?.invalidate()
        pipeline.videoDecoder = nil
        frameMailbox.clear()
    }
}
