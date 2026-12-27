// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.
//
// Zero-lock protocol-6 UDP media-lane session: runs PING/PONG, PROBE/PROBE_ACK,
// AEAD + ReplayWindow, Cauchy RS FrameStore, DecoderLoad (BEHIND + decode10us +
// 2 s stall recovery), 10 s M8 PathBehindTracker, VideoToolboxDecoder dispatch,
// 5 ms Opus ScreenAudioPlayer dispatch, 40-byte M7 REPORT pacing, IDLE
// captureBlocked detection, 1 s stall / 5 s REST refresh, and END handling on
// a single `ThreadRole.mediaReceive` event loop.

import CryptoKit
import Darwin
import DishCore
import Foundation

/// Live telemetry snapshot read lock-free by `@MainActor` UI/coordinator code.
package struct ScreenMediaTelemetry: Equatable, Sendable {
    package var width: Int
    package var height: Int
    package var fps: Int
    package var latencyMs: Int?
    package var isStalled: Bool
    package var isCaptureBlocked: Bool
    package var hasFirstPicture: Bool
    package var acceptedDatagrams: UInt64
    package var reportsSent: UInt64

    package init(
        width: Int = 0,
        height: Int = 0,
        fps: Int = 0,
        latencyMs: Int? = nil,
        isStalled: Bool = false,
        isCaptureBlocked: Bool = false,
        hasFirstPicture: Bool = false,
        acceptedDatagrams: UInt64 = 0,
        reportsSent: UInt64 = 0
    ) {
        self.width = width
        self.height = height
        self.fps = fps
        self.latencyMs = latencyMs
        self.isStalled = isStalled
        self.isCaptureBlocked = isCaptureBlocked
        self.hasFirstPicture = hasFirstPicture
        self.acceptedDatagrams = acceptedDatagrams
        self.reportsSent = reportsSent
    }
}

/// Callback hooks emitted out of `ScreenMediaSession` (caller hops to `@MainActor`).
struct ScreenMediaCallbacks: Sendable {
    var onEnded: @Sendable (ScreenEndReason) -> Void = { _ in }
    var onNeedsRestRefresh: @Sendable () -> Void = {}
    var onAudioOutputLost: @Sendable () -> Void = {}
    var onFatalDecoderError: @Sendable () -> Void = {}
}

/// Desired live track configuration posted from `@MainActor` to `ThreadRole.mediaReceive`.
final class MediaTrackConfig: Sendable {
    let video: ScreenVideoStreamSpec?
    let audioEnabled: Bool

    init(video: ScreenVideoStreamSpec?, audioEnabled: Bool) {
        self.video = video
        self.audioEnabled = audioEnabled
    }
}

/// One active protocol-6 media-lane stream over an existing bound `MediaUdpSocket`.
final class ScreenMediaSession: MediaSocketDelegate, @unchecked Sendable {

    let streamId: UInt32
    let frameMailbox: ScreenFrameMailbox

    let socket: MediaUdpSocket
    let destination: sockaddr_in
    let clientToHostKey: SymmetricKey
    let hostToClientKey: SymmetricKey
    let aead: MediaAead
    let reportEveryFrames: Int
    let maxFrameBytes: Int
    let callbacks: ScreenMediaCallbacks
    let audioPlayerFactory: @Sendable () -> ScreenAudioPlayer

    let completions = DecodeCompletionRing()
    let trackConfigMailbox = Mailbox<MediaTrackConfig>()
    let telemetryStore = ScreenTelemetryStore()

    // Atomic state read off-thread by `@MainActor` (zero locks).
    let activeFlag = AtomicBool(false)
    let endedNotified = AtomicBool(false)
    let hasVideoFlag: AtomicBool
    let widthWord = AtomicWord.allocate(0)
    let heightWord = AtomicWord.allocate(0)
    let fpsWord = AtomicWord.allocate(0)
    let latencyMsWord = AtomicWord.allocate(-1)
    let stalledFlag = AtomicBool(false)
    let captureBlockedFlag = AtomicBool(false)
    let firstPictureFlag = AtomicBool(false)
    let acceptedDatagramsWord = AtomicWord.allocate(0)
    let reportsSentWord = AtomicWord.allocate(0)

    // Protocol & codec state owned EXCLUSIVELY by `ThreadRole.mediaReceive`
    // while active (and by caller before `start()` / after `socket.stopLoop()`).
    let createdAtUs: UInt64
    var videoDecoder: VideoToolboxDecoder?
    var audioPlayer: ScreenAudioPlayer?
    var currentVideoSpec: ScreenVideoStreamSpec?
    var hasVideoOnLoop: Bool
    var audioActiveOnLoop: Bool
    var frameIntervalUs: UInt64
    var sendPacketNumber: UInt64 = 0
    var pingSeq: UInt32 = 0
    var lastPingSentUs: UInt64 = 0
    var lastReportSentUs: UInt64 = 0
    var lastAcceptedDatagramUs: UInt64 = 0
    var lastRestRefreshUs: UInt64 = 0
    var acceptedAnyDatagram = false
    var replay = ReplayWindow()
    var frameStore: FrameStore
    var decoderLoad = DecoderLoad()
    var pathBehind = PathBehindTracker()
    var streamClock = StreamClock()
    var completedSinceReport = 0
    var lastEchoSendTimeUs: UInt32 = 0
    var lastEchoArrivalUs: UInt32 = 0
    var hasEcho = false
    var lastEchoAtUs: UInt64 = 0
    var lastPipelineUs: UInt16 = 0
    var fpsWindowStartUs: UInt64 = 0
    var fpsWindowFrames = 0
    var rateWindowStartUs: UInt64 = 0
    var rateWindowBytes: UInt64 = 0
    var lossWindowStartHighest: UInt64 = 0
    var lossWindowStartReceived: UInt64 = 0
    var hasLastVideoJitterSample = false
    var lastVideoArrivalUs: UInt64 = 0
    var lastVideoSendTimeUs: UInt32 = 0
    var jitterEwma16: Int64 = 0
    var consecutiveDecodeFailures = 0

    var hasVideo: Bool {
        hasVideoFlag.get()
    }

    init?(
        offer: ScreenStreamOffer,
        hostAddress: String,
        pairingKeyData: Data,
        viewerSalt: Data,
        socket: MediaUdpSocket,
        frameMailbox: ScreenFrameMailbox = ScreenFrameMailbox(),
        audioPlayerFactory: @escaping @Sendable () -> ScreenAudioPlayer = { ScreenAudioPlayer() },
        callbacks: ScreenMediaCallbacks = ScreenMediaCallbacks()
    ) {
        guard let dest = MediaUdpSocket.resolveIPv4(host: hostAddress, port: offer.port),
              let streamSalt = hexToBytes(offer.salt),
              streamSalt.count == ScreenMediaConstants.saltBytes,
              viewerSalt.count == ScreenMediaConstants.saltBytes else
        {
            return nil
        }

        streamId = offer.id
        self.frameMailbox = frameMailbox
        self.socket = socket
        destination = dest
        (clientToHostKey, hostToClientKey) = Self.deriveKeyPair(
            pairingKeyData: pairingKeyData,
            streamSalt: streamSalt,
            viewerSalt: viewerSalt,
            streamId: offer.id
        )
        aead = offer.aead
        reportEveryFrames = max(1, offer.reportEveryFrames)
        maxFrameBytes = offer.maxFrameBytes
        currentVideoSpec = offer.video
        hasVideoOnLoop = offer.video != nil
        hasVideoFlag = AtomicBool(offer.video != nil)
        audioActiveOnLoop = offer.audio != nil
        frameIntervalUs = UInt64(1_000_000 / max(1, offer.video?.fps ?? 60))
        self.audioPlayerFactory = audioPlayerFactory
        self.callbacks = callbacks
        createdAtUs = MediaUdpSocket.monotonicNowUs()
        frameStore = FrameStore(maxFrameBytes: offer.maxFrameBytes)
        telemetryStore.configureFromOffer(video: offer.video, audio: offer.audio, telemetry: offer.telemetry)
        configureCodecs(offer: offer, socket: socket)
    }

    private static func deriveKeyPair(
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

    private func configureCodecs(offer: ScreenStreamOffer, socket: MediaUdpSocket) {
        if let video = offer.video {
            widthWord.store(Int64(video.width))
            heightWord.store(Int64(video.height))
            let wakeSocket = socket
            videoDecoder = VideoToolboxDecoder(
                codec: video.codec,
                initialHdr10: video.isHdr10,
                frameMailbox: frameMailbox,
                completions: completions,
                onEventReady: { wakeSocket.wake() }
            )
        }
        if offer.audio != nil {
            audioPlayer = audioPlayerFactory()
        }
    }

    deinit {
        stop()
        widthWord.deallocate()
        heightWord.deallocate()
        fpsWord.deallocate()
        latencyMsWord.deallocate()
        acceptedDatagramsWord.deallocate()
        reportsSentWord.deallocate()
    }

    private static let lifecycleQueueKey = DispatchSpecificKey<UInt8>()
    private static let lifecycleQueue: DispatchQueue = {
        let queue = DispatchQueue(label: "dish.screen.sessionLifecycle", qos: .userInitiated, autoreleaseFrequency: .workItem)
        queue.setSpecific(key: lifecycleQueueKey, value: 1)
        return queue
    }()

    func start() {
        guard !activeFlag.getAndSet(true) else { return }
        runOnLifecycleSync {
            startOnLifecycleQueue()
        }
    }

    /// Non-blocking start serialized behind any pending `stopAsync` on `lifecycleQueue`.
    func startAsync() {
        guard !activeFlag.getAndSet(true) else { return }
        Self.lifecycleQueue.async { [self] in
            guard activeFlag.get() else { return }
            startOnLifecycleQueue()
        }
    }

    /// Lock-free track reconfiguration for a live `keep` stream (gaining/losing video or audio).
    func updateTracks(video: ScreenVideoStreamSpec?, audioEnabled: Bool) {
        hasVideoFlag.set(video != nil)
        trackConfigMailbox.post(MediaTrackConfig(video: video, audioEnabled: audioEnabled))
        socket.wake()
    }

    func stop() {
        guard activeFlag.getAndSet(false) else { return }
        socket.requestStop()
        runOnLifecycleSync {
            finishStopOnLifecycleQueue()
        }
    }

    /// Non-blocking teardown for `@MainActor` callers: wakes the media socket
    /// immediately and runs blocking thread/AudioUnit/VideoToolbox joins on
    /// `lifecycleQueue`. Optional `then` runs strictly after teardown completes.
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
        lifecycleQueue.async {
            socket.close()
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
        if audioActiveOnLoop {
            audioActiveOnLoop = audioPlayer?.start(onOutputLost: callbacks.onAudioOutputLost) ?? false
        }
        socket.start(delegate: self)
        socket.wake()
    }

    private func finishStopOnLifecycleQueue() {
        socket.stopLoop()
        audioActiveOnLoop = false
        audioPlayer?.stop()
        videoDecoder?.invalidate()
        videoDecoder = nil
        frameMailbox.clear()
    }
}

extension ScreenMediaSession {
    func telemetrySnapshot() -> ScreenMediaTelemetry {
        // Acquire `firstPictureFlag` before reading frame metrics to pair with the
        // release store at the end of `applyDecodedFrame`.
        let hasFirstPicture = firstPictureFlag.get()
        let rawLatency = latencyMsWord.load()
        return ScreenMediaTelemetry(
            width: Int(widthWord.load()),
            height: Int(heightWord.load()),
            fps: Int(fpsWord.load()),
            latencyMs: rawLatency >= 0 ? Int(rawLatency) : nil,
            isStalled: stalledFlag.get(),
            isCaptureBlocked: captureBlockedFlag.get(),
            hasFirstPicture: hasFirstPicture,
            acceptedDatagrams: UInt64(bitPattern: acceptedDatagramsWord.load()),
            reportsSent: UInt64(bitPattern: reportsSentWord.load())
        )
    }

    /// Lock-free canonical D-95 14-field per-stage telemetry snapshot.
    func perStageTelemetrySnapshot(encoderName: String? = nil) -> ScreenTelemetrySnapshot {
        telemetryStore.snapshot(renderUs: frameMailbox.lastRenderUs, encoderName: encoderName)
    }

    // MARK: - MediaSocketDelegate (runs exclusively on `ThreadRole.mediaReceive`)

    func mediaSocketPollTimeoutMs() -> Int32 {
        (hasVideoOnLoop && frameStore.hasUnreportedOverdueFrame) ? 1 : MediaUdpSocket.defaultPollIntervalMs
    }

    func mediaSocketDidReceive(_ datagram: UnsafeRawBufferPointer, nowUs: UInt64) {
        guard activeFlag.get() else { return }
        processPendingTrackConfig()
        guard let header = MediaCrypto.parseHeader(datagram),
              header.streamId == streamId,
              replay.shouldAccept(header.packetNumber),
              let (_, inner) = try? MediaCrypto.openDatagram(
                  datagram,
                  aead: aead,
                  key: hostToClientKey,
                  expectedStreamId: streamId
              ) else
        {
            return
        }
        let streamNowUs = nowUs &- createdAtUs
        replay.commit(header.packetNumber, nowUs: streamNowUs)
        acceptedAnyDatagram = true
        lastAcceptedDatagramUs = nowUs
        stalledFlag.set(false)
        acceptedDatagramsWord.fetchAddRelaxed(1)
        recordRateAndLoss(datagramBytes: datagram.count, nowUs: nowUs)

        handlePlaintext(inner, datagramBytes: datagram.count, nowUs: nowUs, streamNowUs: streamNowUs)
    }

    func mediaSocketDidTick(nowUs: UInt64) {
        guard activeFlag.get() else { return }
        processPendingTrackConfig()
        let streamNowUs = nowUs &- createdAtUs
        drainDecodeCompletions(nowUs: nowUs, streamNowUs: streamNowUs)
        checkDecoderStall(streamNowUs: streamNowUs)
        checkPingCadence(nowUs: nowUs, streamNowUs: streamNowUs)
        checkPeriodicReport(nowUs: nowUs, streamNowUs: streamNowUs)
        checkLinkStall(nowUs: nowUs)
    }
}
