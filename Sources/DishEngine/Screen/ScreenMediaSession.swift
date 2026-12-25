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
    var onFrameChanged: @Sendable () -> Void = {}
    var onAudioOutputLost: @Sendable () -> Void = {}
    var onFatalDecoderError: @Sendable () -> Void = {}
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
    let frameIntervalUs: UInt64
    let hasVideo: Bool
    let callbacks: ScreenMediaCallbacks

    let completions = DecodeCompletionRing()
    var videoDecoder: VideoToolboxDecoder?
    var audioPlayer: ScreenAudioPlayer?

    // Atomic state read off-thread by `@MainActor` (zero locks).
    let activeFlag = AtomicBool(false)
    let endedNotified = AtomicBool(false)
    let audioEnabledFlag = AtomicBool(false)
    let widthWord = AtomicWord.allocate(0)
    let heightWord = AtomicWord.allocate(0)
    let fpsWord = AtomicWord.allocate(0)
    let latencyMsWord = AtomicWord.allocate(-1)
    let stalledFlag = AtomicBool(false)
    let captureBlockedFlag = AtomicBool(false)
    let firstPictureFlag = AtomicBool(false)
    let acceptedDatagramsWord = AtomicWord.allocate(0)
    let reportsSentWord = AtomicWord.allocate(0)

    // Protocol state owned EXCLUSIVELY by `ThreadRole.mediaReceive`.
    let createdAtUs: UInt64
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
    var consecutiveDecodeFailures = 0

    init?(
        offer: ScreenStreamOffer,
        hostAddress: String,
        pairingKeyData: Data,
        viewerSalt: Data,
        socket: MediaUdpSocket,
        frameMailbox: ScreenFrameMailbox = ScreenFrameMailbox(),
        audioPlayer: ScreenAudioPlayer? = nil,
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
        frameIntervalUs = UInt64(1_000_000 / max(1, offer.video?.fps ?? 60))
        hasVideo = offer.video != nil
        self.callbacks = callbacks
        createdAtUs = MediaUdpSocket.monotonicNowUs()
        frameStore = FrameStore(maxFrameBytes: offer.maxFrameBytes)
        configureCodecs(offer: offer, socket: socket, audioPlayer: audioPlayer)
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

    private func configureCodecs(offer: ScreenStreamOffer, socket: MediaUdpSocket, audioPlayer: ScreenAudioPlayer?) {
        if let video = offer.video {
            widthWord.store(Int64(video.width))
            heightWord.store(Int64(video.height))
            let wakeSocket = socket
            videoDecoder = VideoToolboxDecoder(
                codec: video.codec,
                frameMailbox: frameMailbox,
                completions: completions,
                onEventReady: { wakeSocket.wake() }
            )
        }
        if offer.audio != nil {
            self.audioPlayer = audioPlayer ?? ScreenAudioPlayer()
            audioEnabledFlag.set(true)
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

    func start() {
        guard !activeFlag.getAndSet(true) else { return }
        if audioEnabledFlag.get() {
            let onLost = callbacks.onAudioOutputLost
            _ = audioPlayer?.start(onOutputLost: onLost)
        }
        socket.start(delegate: self)
        socket.wake()
    }

    func setAudioActive(_ enabled: Bool, audioFactory: () -> ScreenAudioPlayer = { ScreenAudioPlayer() }) {
        let wasEnabled = audioEnabledFlag.getAndSet(enabled)
        guard enabled != wasEnabled else { return }
        if enabled {
            let player = audioPlayer ?? audioFactory()
            audioPlayer = player
            let onLost = callbacks.onAudioOutputLost
            _ = player.start(onOutputLost: onLost)
        } else {
            audioPlayer?.stop()
        }
    }

    func stop() {
        guard activeFlag.getAndSet(false) else { return }
        socket.stopLoop()
        audioPlayer?.stop()
        videoDecoder?.invalidate()
        frameMailbox.clear()
    }

    func telemetrySnapshot() -> ScreenMediaTelemetry {
        let rawLatency = latencyMsWord.load()
        return ScreenMediaTelemetry(
            width: Int(widthWord.load()),
            height: Int(heightWord.load()),
            fps: Int(fpsWord.load()),
            latencyMs: rawLatency >= 0 ? Int(rawLatency) : nil,
            isStalled: stalledFlag.get(),
            isCaptureBlocked: captureBlockedFlag.get(),
            hasFirstPicture: firstPictureFlag.get(),
            acceptedDatagrams: UInt64(bitPattern: acceptedDatagramsWord.load()),
            reportsSent: UInt64(bitPattern: reportsSentWord.load())
        )
    }

    // MARK: - MediaSocketDelegate (runs exclusively on `ThreadRole.mediaReceive`)

    func mediaSocketDidReceive(_ datagram: UnsafeRawBufferPointer, nowUs: UInt64) {
        guard activeFlag.get() else { return }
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

        handlePlaintext(inner, datagramBytes: datagram.count, nowUs: nowUs, streamNowUs: streamNowUs)
    }

    func mediaSocketDidTick(nowUs: UInt64) {
        guard activeFlag.get() else { return }
        let streamNowUs = nowUs &- createdAtUs
        drainDecodeCompletions(nowUs: nowUs, streamNowUs: streamNowUs)
        checkDecoderStall(streamNowUs: streamNowUs)
        checkPingCadence(nowUs: nowUs, streamNowUs: streamNowUs)
        checkPeriodicReport(nowUs: nowUs, streamNowUs: streamNowUs)
        checkLinkStall(nowUs: nowUs)
    }
}
