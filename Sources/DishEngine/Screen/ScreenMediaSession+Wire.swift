// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.
//
// Wire message handling, REPORT construction, PING/PROBE_ACK sending, and
// decoder completion processing on `ScreenMediaSession`'s single
// `ThreadRole.mediaReceive` thread.

import DishCore
import Foundation

private struct DecodedFrameSummary {
    let frame: UInt32
    let completeAtUs: UInt64
    let outputAtUs: UInt64
    let decodeUs: Int
    let sendTimeUs: UInt32
    let captureAgeUs: UInt32
    let width: Int
    let height: Int
}

extension ScreenMediaSession {

    func processPendingTrackConfig() {
        guard let config = trackConfigMailbox.take() else { return }
        if let strategy = config.captureStrategy {
            storeCaptureStrategy(strategy)
        }
        reconcileAudioTrackOnLoop(enabled: config.audioEnabled, channels: config.audioChannels)
        switch config.videoUpdate {
        case .unchanged:
            break
        case let .replace(spec):
            reconcileVideoTrackOnLoop(spec: spec)
        case let .merge(codec, width, height, fps, chroma):
            let merged = Self.mergeVideoSpec(
                existing: currentVideoSpec,
                codec: codec,
                width: width,
                height: height,
                fps: fps,
                chroma: chroma
            )
            reconcileVideoTrackOnLoop(spec: merged)
        }
    }

    private func reconcileAudioTrackOnLoop(enabled: Bool, channels: Int) {
        let normalizedChannels = ScreenAudioPlayer.normalizeChannels(channels)
        // ERR-WIRE-16: NEVER construct or replace ScreenAudioPlayer on ThreadRole.mediaReceive!
        // Keep the single persistent player and update its pre-allocated 3-bank decoder target atomically.
        if normalizedChannels != audioChannelsOnLoop {
            audioChannelsOnLoop = normalizedChannels
            audioPlayer?.setTargetChannels(normalizedChannels)
        }
        if enabled == audioActiveOnLoop {
            return
        }
        if enabled {
            audioActiveOnLoop = true
            audioPlayer?.startAsync(onOutputLost: callbacks.onAudioOutputLost)
        } else {
            audioActiveOnLoop = false
            audioPlayer?.stopAsync()
        }
    }

    private func reconcileVideoTrackOnLoop(spec: ScreenVideoStreamSpec?) {
        guard spec != currentVideoSpec else { return }
        if let prev = currentVideoSpec, let next = spec {
            // APP-EDGE-24 / RES-5: FPS-only and resolution/HDR-only updates keep VTDecompressionSession,
            // FrameStore, and frameMailbox alive with ZERO black flash!
            currentVideoSpec = next
            applyVideoTrackDimensions(next)
            telemetryStore.updateVideoTrack(next)
            guard prev.codec != next.codec || prev.chroma != next.chroma else { return }
            videoDecoder?.retire()
            storeCodec(next.codec)
            videoDecoder = makeVideoDecoder(for: next)
            return
        }
        resetVideoTrackLoopState(spec: spec)
        currentVideoSpec = spec
        if let video = spec {
            hasVideoOnLoop = true
            hasVideoFlag.set(true)
            applyVideoTrackDimensions(video)
            storeCodec(video.codec)
            videoDecoder = makeVideoDecoder(for: video)
        } else {
            hasVideoOnLoop = false
            hasVideoFlag.set(false)
            widthWord.store(0)
            heightWord.store(0)
            storeCodec(nil)
        }
    }

    private func applyVideoTrackDimensions(_ video: ScreenVideoStreamSpec) {
        frameIntervalUs = UInt64(1_000_000 / max(1, video.fps))
        widthWord.store(Int64(video.width))
        heightWord.store(Int64(video.height))
    }

    private func makeVideoDecoder(for video: ScreenVideoStreamSpec) -> VideoToolboxDecoder {
        let wakeSocket = socket
        return VideoToolboxDecoder(
            codec: video.codec,
            initialHdr10: video.isHdr10,
            initialChroma444: video.chroma == .yuv444,
            frameMailbox: frameMailbox,
            completions: completions,
            onEventReady: { wakeSocket.wake() }
        )
    }

    private func resetVideoTrackLoopState(spec: ScreenVideoStreamSpec?) {
        videoDecoder?.retire()
        videoDecoder = nil
        frameMailbox.clear()
        while completions.pop() != nil {}
        frameStore.resetForColdTeardown()
        frameStore = SimdFrameReassembler(maxFrameBytes: maxFrameBytes)
        cursorAssembler.reset()
        decoderLoad.reset()
        pathBehind.reset()
        telemetryStore.resetVideoStats()
        telemetryStore.updateVideoTrack(spec)
        completedSinceReport = 0
        lastPipelineUs = 0
        fpsWindowStartUs = 0
        fpsWindowFrames = 0
        lossWindowStartUs = 0
        lossWindowShownFrames = 0
        lossWindowLostFrames = 0
        lastDecodedFrameNumber = 0
        hasLastVideoJitterSample = false
        jitterEwma16 = 0
        consecutiveDecodeFailures = 0
        captureBlockedFlag.set(false)
        firstPictureFlag.set(false)
        fpsWord.store(0)
        latencyMsWord.store(-1)
        decodeTenthsMsWord.store(-1)
        lossTenthsPercentWord.store(0)
    }

    func handlePlaintext(_ plaintext: Data, datagramBytes: Int, nowUs: UInt64, streamNowUs: UInt64) {
        guard let message = ScreenWire.decodeInbound(plaintext, datagramBytes: datagramBytes) else { return }
        switch message {
        case let .probe(probe):
            sendProbeAck(probeId: probe.probeId, datagramBytes: probe.datagramBytes, token: probe.token)
        case let .pong(pong):
            handlePong(pong, streamNowUs: streamNowUs)
        case let .video(shard):
            handleVideoPacket(shard, nowUs: nowUs, streamNowUs: streamNowUs)
        case let .audio(packet):
            handleAudioPacket(packet, nowUs: nowUs, streamNowUs: streamNowUs)
        case let .idle(idle):
            handleIdle(idle, nowUs: nowUs, streamNowUs: streamNowUs)
        case let .end(endPacket):
            handleEnd(endPacket.reason)
        case let .cursor(cursorPacket):
            handleCursorPacket(cursorPacket)
        }
    }

    // MARK: - Inbound message handlers

    private func handlePong(_ pong: ScreenPongPacket, streamNowUs: UInt64) {
        streamClock.recordPong(pong, receivedAtUs: streamNowUs)
        if let bestRtt = streamClock.bestRttUs {
            let tenthsMs = Int64((bestRtt &+ 50) / 100)
            rttTenthsMsWord.store(tenthsMs)
        }
        if let rttUs = streamClock.lastRttUs {
            telemetryStore.recordNetworkRttUs(rttUs)
        }
    }

    private func handleVideoPacket(_ packet: ScreenVideoPacket, nowUs: UInt64, streamNowUs: UInt64) {
        guard hasVideoOnLoop else { return }
        captureBlockedFlag.set(false)
        noteEcho(sendTimeUs: packet.sendTimeUs, nowUs: nowUs, streamNowUs: streamNowUs)
        recordVideoJitter(sendTimeUs: packet.sendTimeUs, arrivalUs: streamNowUs)
        var shouldReport = false
        if pathBehind.observeDatagram(arrivalUs: streamNowUs, sendTimeUs: packet.sendTimeUs, frameIntervalUs: frameIntervalUs) {
            shouldReport = true
        }
        let step = frameStore.ingestVideo(packet, arrivalUs: streamNowUs)
        if step.completedCount > 0 {
            completedSinceReport += step.completedCount
            if pathBehind.isPathBehind || completedSinceReport >= reportEveryFrames {
                shouldReport = true
            }
        }
        if step.newlyLateGap != nil {
            shouldReport = true
        }
        dispatchReadyFrames(frameStore.readyFrames, nowUs: nowUs, streamNowUs: streamNowUs)
        frameStore.clearReadyFrames()
        if shouldReport {
            sendReport(nowUs: nowUs, streamNowUs: streamNowUs)
        }
    }

    private func handleAudioPacket(_ packet: ScreenAudioPacket, nowUs: UInt64, streamNowUs: UInt64) {
        noteEcho(sendTimeUs: packet.sendTimeUs, nowUs: nowUs, streamNowUs: streamNowUs)
        if let declared = packet.flags.declaredChannels, declared != audioChannelsOnLoop {
            audioChannelsOnLoop = declared
            audioPlayer?.setTargetChannels(declared)
        }
        if audioActiveOnLoop {
            audioPlayer?.enqueue(packet)
        }
    }

    private func handleIdle(_ idle: ScreenIdlePacket, nowUs: UInt64, streamNowUs: UInt64) {
        noteEcho(sendTimeUs: idle.sendTimeUs, nowUs: nowUs, streamNowUs: streamNowUs)
        captureBlockedFlag.set(hasVideoOnLoop && idle.state == .captureBlocked)
        guard hasVideoOnLoop else { return }
        let step = frameStore.ingestIdle(idle, arrivalUs: streamNowUs)
        if step.newlyLateGap != nil {
            sendReport(nowUs: nowUs, streamNowUs: streamNowUs)
        }
    }

    private func handleEnd(_ reason: ScreenEndReason) {
        guard !endedNotified.getAndSet(true) else { return }
        callbacks.onEnded(reason)
    }

    private func handleCursorPacket(_ packet: ScreenCursorPacket) {
        frameMailbox.publishCursor(cursorAssembler.ingest(packet))
    }

    private func dispatchReadyFrames(_ ready: [SlabReadyVideoFrame], nowUs: UInt64, streamNowUs: UInt64) {
        guard let videoDecoder else {
            for frame in ready {
                frameStore.recycleSlab(frame.slab)
            }
            return
        }
        var reportNow = false
        for frame in ready {
            telemetryStore.recordHostFrameTiming(
                capture10us: frame.capture10us,
                encode10us: frame.encode10us,
                captureAgeUs: frame.captureAgeUs,
                isHdr10: frame.isHdr10
            )
            if case .behindChanged = decoderLoad.onSubmit(nowUs: streamNowUs) {
                reportNow = true
            }
            videoDecoder.submitDirect(
                frameNumber: frame.frame,
                buffer: frame.slab.bufferPointer(length: frame.byteCount),
                completeAtUs: frame.completeArrivalUs,
                frameIntervalUs: frameIntervalUs,
                sendTimeUs: frame.sendTimeUs,
                captureAgeUs: frame.captureAgeUs,
                isHdr10: frame.isHdr10,
                isChroma444: frame.isChroma444
            )
            frameStore.recycleSlab(frame.slab)
        }
        if reportNow {
            sendReport(nowUs: nowUs, streamNowUs: streamNowUs)
        }
    }

    // MARK: - Tick tasks

    func drainDecodeCompletions(nowUs: UInt64, streamNowUs: UInt64) {
        var shouldReport = false
        while let event = completions.pop() {
            switch event {
            case let .decoded(generation, frame, completeAtUs, outputAtUs, decodeUs, sendTimeUs, captureAgeUs, width, height):
                guard hasVideoOnLoop, let decoder = videoDecoder, generation == decoder.currentGeneration else { continue }
                let summary = DecodedFrameSummary(
                    frame: frame,
                    completeAtUs: completeAtUs,
                    outputAtUs: outputAtUs,
                    decodeUs: decodeUs,
                    sendTimeUs: sendTimeUs,
                    captureAgeUs: captureAgeUs,
                    width: width,
                    height: height
                )
                if applyDecodedFrame(summary, nowUs: nowUs, streamNowUs: streamNowUs) {
                    shouldReport = true
                }
            case let .failed(generation):
                guard let decoder = videoDecoder, generation == decoder.currentGeneration else { continue }
                consecutiveDecodeFailures += 1
                telemetryStore.recordFrameDropped()
                decoder.reset()
                frameStore.resetDecoderState()
                decoderLoad.reset()
                shouldReport = true
                if consecutiveDecodeFailures >= 8 {
                    callbacks.onFatalDecoderError()
                }
            }
        }
        if shouldReport {
            sendReport(nowUs: nowUs, streamNowUs: streamNowUs)
        }
    }

    private func applyDecodedFrame(_ summary: DecodedFrameSummary, nowUs: UInt64, streamNowUs: UInt64) -> Bool {
        consecutiveDecodeFailures = 0
        widthWord.store(Int64(summary.width))
        heightWord.store(Int64(summary.height))
        frameStore.markDecoded(frame: summary.frame)
        let outputStreamUs = summary.outputAtUs >= createdAtUs ? (summary.outputAtUs &- createdAtUs) : streamNowUs
        let pipelineDelta = outputStreamUs >= summary.completeAtUs ? (outputStreamUs &- summary.completeAtUs) : 0
        lastPipelineUs = UInt16(min(pipelineDelta, UInt64(UInt16.max)))
        let decode10 = decoderLoad.decode10us(nowUs: outputStreamUs)
        let effectiveDecodeUs = decode10 > 0 ? UInt64(decode10) * 10 : pipelineDelta
        decodeTenthsMsWord.store(Int64((effectiveDecodeUs &+ 50) / 100))
        telemetryStore.recordDecodeCompleted(
            decodeUs: summary.decodeUs,
            pipelineUs: Int(min(pipelineDelta, UInt64(Int.max))) + frameMailbox.lastRenderUs
        )
        if let latencyMs = streamClock.estimatedLatencyMs(
            sendTimeUs: summary.sendTimeUs,
            captureAgeUs: summary.captureAgeUs,
            displayedAtUs: outputStreamUs
        ) {
            latencyMsWord.store(Int64(latencyMs))
        }
        let loadEvent = decoderLoad.onOutput(nowUs: outputStreamUs)
        recordFrameLoss(frameNumber: summary.frame, nowUs: nowUs)
        recordFrameRate(nowUs: nowUs)
        // Publish `firstPictureFlag` last so readers observing `hasFirstPicture == true`
        // are guaranteed to see the first frame's dimensions, decode time, and latency.
        firstPictureFlag.set(true)
        if case .behindChanged = loadEvent {
            return true
        }
        return decoderLoad.isBehind
    }

    func checkDecoderStall(streamNowUs: UInt64) {
        guard hasVideoOnLoop else { return }
        switch decoderLoad.tick(nowUs: streamNowUs) {
        case .none:
            break
        case .behindChanged:
            sendReport(nowUs: MediaUdpSocket.monotonicNowUs(), streamNowUs: streamNowUs)
        case .stalled:
            videoDecoder?.reset()
            frameStore.resetDecoderState()
            decoderLoad.reset()
            sendReport(nowUs: MediaUdpSocket.monotonicNowUs(), streamNowUs: streamNowUs)
        }
    }

    func checkPingCadence(nowUs: UInt64, streamNowUs: UInt64) {
        let intervalMs = acceptedAnyDatagram
            ? ScreenMediaConstants.steadyPingIntervalMs
            : ScreenMediaConstants.openingPingIntervalMs
        let intervalUs = UInt64(intervalMs) * 1000
        guard lastPingSentUs == 0 || (nowUs &- lastPingSentUs) >= intervalUs else { return }
        lastPingSentUs = nowUs
        pingSeq &+= 1
        let payload = ScreenWire.encodePing(ScreenPingPacket(seq: pingSeq, clientTimeUs: streamNowUs))
        sendPlaintext(payload)
    }

    func checkPeriodicReport(nowUs: UInt64, streamNowUs: UInt64) {
        let elapsed = lastReportSentUs == 0 ? ScreenMediaConstants.reportPeriodicIntervalUs : (nowUs &- lastReportSentUs)
        let newlyLate = hasVideoOnLoop && frameStore.pollLateGap(nowUs: streamNowUs) != nil
        if newlyLate || elapsed >= ScreenMediaConstants.reportPeriodicIntervalUs {
            sendReport(nowUs: nowUs, streamNowUs: streamNowUs)
        }
    }

    func checkLinkStall(nowUs: UInt64) {
        let reference = acceptedAnyDatagram ? lastAcceptedDatagramUs : createdAtUs
        let silentUs = nowUs &- reference
        if silentUs >= ScreenMediaConstants.streamStallNoticeUs {
            stalledFlag.set(true)
        }
        if silentUs >= ScreenMediaConstants.streamStallRefreshUs,
           lastRestRefreshUs == 0 || (nowUs &- lastRestRefreshUs) >= ScreenMediaConstants.streamStallRefreshUs
        {
            lastRestRefreshUs = nowUs
            callbacks.onNeedsRestRefresh()
        }
    }

    // MARK: - Outbound framing

    private func sendProbeAck(probeId: UInt16, datagramBytes: UInt16, token: Data) {
        let payload = ScreenWire.encodeProbeAck(
            ScreenProbeAckPacket(probeId: probeId, datagramBytes: datagramBytes, token: token)
        )
        sendPlaintext(payload)
    }

    func sendReport(nowUs: UInt64, streamNowUs: UInt64) {
        lastReportSentUs = nowUs
        completedSinceReport = 0
        pathBehind.noteReportSent(atUs: streamNowUs)
        let (flags, gapFrame, needed) = currentReportGapAndFlags(streamNowUs: streamNowUs)
        let echo = currentEchoFields(nowUs: nowUs)
        let report = ScreenReportPacket(
            flags: flags,
            ackFrame: hasVideoOnLoop ? frameStore.ackFrame : 0,
            ackMask: hasVideoOnLoop ? frameStore.ackMask : 0,
            highestFrame: hasVideoOnLoop ? frameStore.highestFrame : 0,
            highestPacket: UInt32(truncatingIfNeeded: replay.highestPacket),
            receivedPackets: UInt32(truncatingIfNeeded: replay.receivedPackets),
            echoSendTimeUs: echo.sendTimeUs,
            echoArrivalUs: echo.arrivalUs,
            holdUs: echo.holdUs,
            maxLossRun: replay.maxLossRun(nowUs: streamNowUs),
            pipelineUs: hasVideoOnLoop ? lastPipelineUs : 0,
            decode10us: hasVideoOnLoop ? decoderLoad.decode10us(nowUs: streamNowUs) : 0,
            timing: hasVideoOnLoop ? frameStore.recentTiming : [],
            gapFrame: gapFrame,
            needed: needed
        )
        if sendPlaintext(ScreenWire.encodeReport(report)) {
            reportsSentWord.fetchAddRelaxed(1)
        }
    }

    private func currentReportGapAndFlags(streamNowUs: UInt64) -> (flags: ScreenReportFlags, gapFrame: UInt32, needed: [UInt8]) {
        guard hasVideoOnLoop else { return ([], 0, []) }
        var flags: ScreenReportFlags = []
        var gapFrame: UInt32 = 0
        var needed: [UInt8] = []
        if let late = frameStore.currentLateGap(nowUs: streamNowUs) {
            flags.insert(.gap)
            gapFrame = late.gapFrame
            needed = late.needed
        }
        if frameStore.needsKeyframe {
            flags.insert(.needKeyframe)
        }
        if decoderLoad.isBehind {
            flags.insert(.behind)
        }
        return (flags, gapFrame, needed)
    }

    private func currentEchoFields(nowUs: UInt64) -> (sendTimeUs: UInt32, arrivalUs: UInt32, holdUs: UInt16) {
        guard hasEcho else { return (0, 0, ScreenMediaConstants.nothingToEchoHoldUs) }
        let delta = nowUs >= lastEchoAtUs ? (nowUs &- lastEchoAtUs) : 0
        return (lastEchoSendTimeUs, lastEchoArrivalUs, UInt16(min(delta, UInt64(UInt16.max))))
    }

    @discardableResult
    private func sendPlaintext(_ plaintext: Data) -> Bool {
        let packetNumber = sendPacketNumber
        sendPacketNumber &+= 1
        guard let sealed = try? MediaCrypto.sealDatagram(
            aead: aead,
            key: clientToHostKey,
            streamId: streamId,
            packetNumber: packetNumber,
            inner: plaintext
        ) else { return false }
        return sealed.withUnsafeBytes { raw in
            socket.send(raw, to: destination)
        }
    }

    private func noteEcho(sendTimeUs: UInt32, nowUs: UInt64, streamNowUs: UInt64) {
        hasEcho = true
        lastEchoSendTimeUs = sendTimeUs
        lastEchoArrivalUs = UInt32(truncatingIfNeeded: streamNowUs)
        lastEchoAtUs = nowUs
    }
}
