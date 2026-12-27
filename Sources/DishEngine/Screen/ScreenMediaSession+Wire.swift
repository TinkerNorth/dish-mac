// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.
//
// Wire message handling, REPORT construction, PING/PROBE_ACK sending, and
// decoder completion processing on `ScreenMediaSession`'s single
// `ThreadRole.mediaReceive` thread.

import DishCore
import Foundation

extension ScreenMediaSession {

    func processPendingTrackConfig() {
        guard let config = trackConfigMailbox.take() else { return }
        if let strategy = config.captureStrategy {
            storeCaptureStrategy(strategy)
        }
        reconcileAudioTrackOnLoop(enabled: config.audioEnabled)
        reconcileVideoTrackOnLoop(spec: config.video)
    }

    private func reconcileAudioTrackOnLoop(enabled: Bool) {
        guard enabled != audioActiveOnLoop else { return }
        if enabled {
            let player = audioPlayer ?? audioPlayerFactory()
            audioPlayer = player
            audioActiveOnLoop = true
            player.startAsync(onOutputLost: callbacks.onAudioOutputLost)
        } else {
            audioActiveOnLoop = false
            audioPlayer?.stopAsync()
        }
    }

    private func reconcileVideoTrackOnLoop(spec: ScreenVideoStreamSpec?) {
        guard spec != currentVideoSpec else { return }
        videoDecoder?.retire()
        videoDecoder = nil
        frameMailbox.clear()
        while completions.pop() != nil {}
        frameStore = FrameStore(maxFrameBytes: maxFrameBytes)
        decoderLoad.reset()
        pathBehind.reset()
        completedSinceReport = 0
        lastPipelineUs = 0
        fpsWindowStartUs = 0
        fpsWindowFrames = 0
        lossWindowStartUs = 0
        lossWindowShownFrames = 0
        lossWindowLostFrames = 0
        lastDecodedFrameNumber = 0
        consecutiveDecodeFailures = 0
        captureBlockedFlag.set(false)
        firstPictureFlag.set(false)
        fpsWord.store(0)
        latencyMsWord.store(-1)
        decodeTenthsMsWord.store(-1)
        lossTenthsPercentWord.store(0)
        currentVideoSpec = spec
        if let video = spec {
            hasVideoOnLoop = true
            hasVideoFlag.set(true)
            frameIntervalUs = UInt64(1_000_000 / max(1, video.fps))
            widthWord.store(Int64(video.width))
            heightWord.store(Int64(video.height))
            storeCodec(video.codec)
            let wakeSocket = socket
            videoDecoder = VideoToolboxDecoder(
                codec: video.codec,
                frameMailbox: frameMailbox,
                completions: completions,
                onEventReady: { wakeSocket.wake() }
            )
        } else {
            hasVideoOnLoop = false
            hasVideoFlag.set(false)
            widthWord.store(0)
            heightWord.store(0)
            storeCodec(nil)
        }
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
        }
    }

    // MARK: - Inbound message handlers

    private func handlePong(_ pong: ScreenPongPacket, streamNowUs: UInt64) {
        streamClock.recordPong(pong, receivedAtUs: streamNowUs)
        if let bestRtt = streamClock.bestRttUs {
            let tenthsMs = Int64((bestRtt &+ 50) / 100)
            rttTenthsMsWord.store(tenthsMs)
        }
    }

    private func handleVideoPacket(_ packet: ScreenVideoPacket, nowUs: UInt64, streamNowUs: UInt64) {
        guard hasVideoOnLoop else { return }
        captureBlockedFlag.set(false)
        noteEcho(sendTimeUs: packet.sendTimeUs, nowUs: nowUs, streamNowUs: streamNowUs)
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
        dispatchReadyFrames(step.readyFrames, nowUs: nowUs, streamNowUs: streamNowUs)
        if shouldReport {
            sendReport(nowUs: nowUs, streamNowUs: streamNowUs)
        }
    }

    private func handleAudioPacket(_ packet: ScreenAudioPacket, nowUs: UInt64, streamNowUs: UInt64) {
        noteEcho(sendTimeUs: packet.sendTimeUs, nowUs: nowUs, streamNowUs: streamNowUs)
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

    private func dispatchReadyFrames(_ ready: [ReadyVideoFrame], nowUs: UInt64, streamNowUs: UInt64) {
        guard let videoDecoder else { return }
        var reportNow = false
        for frame in ready {
            if case .behindChanged = decoderLoad.onSubmit(nowUs: streamNowUs) {
                reportNow = true
            }
            videoDecoder.submit(
                frameNumber: frame.frame,
                data: frame.data,
                completeAtUs: frame.completeArrivalUs,
                sendTimeUs: frame.sendTimeUs,
                captureAgeUs: frame.captureAgeUs
            )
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
            case let .decoded(generation, frame, completeAtUs, outputAtUs, sendTimeUs, captureAgeUs, width, height):
                guard hasVideoOnLoop, let decoder = videoDecoder, generation == decoder.currentGeneration else { continue }
                let info = DecodedFrameTiming(
                    frame: frame,
                    completeAtUs: completeAtUs,
                    outputAtUs: outputAtUs,
                    sendTimeUs: sendTimeUs,
                    captureAgeUs: captureAgeUs,
                    width: width,
                    height: height
                )
                if recordDecodedFrame(info, nowUs: nowUs, streamNowUs: streamNowUs) {
                    shouldReport = true
                }
            case let .failed(generation):
                guard let decoder = videoDecoder, generation == decoder.currentGeneration else { continue }
                consecutiveDecodeFailures += 1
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

    private struct DecodedFrameTiming {
        let frame: UInt32
        let completeAtUs: UInt64
        let outputAtUs: UInt64
        let sendTimeUs: UInt32
        let captureAgeUs: UInt32
        let width: Int
        let height: Int
    }

    private func recordDecodedFrame(_ info: DecodedFrameTiming, nowUs: UInt64, streamNowUs: UInt64) -> Bool {
        consecutiveDecodeFailures = 0
        widthWord.store(Int64(info.width))
        heightWord.store(Int64(info.height))
        frameStore.markDecoded(frame: info.frame)
        let outputStreamUs = info.outputAtUs >= createdAtUs ? (info.outputAtUs &- createdAtUs) : streamNowUs
        let pipelineDelta = outputStreamUs >= info.completeAtUs ? (outputStreamUs &- info.completeAtUs) : 0
        lastPipelineUs = UInt16(min(pipelineDelta, UInt64(UInt16.max)))
        let decode10 = decoderLoad.decode10us(nowUs: outputStreamUs)
        let effectiveDecodeUs = decode10 > 0 ? UInt64(decode10) * 10 : pipelineDelta
        decodeTenthsMsWord.store(Int64((effectiveDecodeUs &+ 50) / 100))
        if let latencyMs = streamClock.estimatedLatencyMs(
            sendTimeUs: info.sendTimeUs,
            captureAgeUs: info.captureAgeUs,
            displayedAtUs: outputStreamUs
        ) {
            latencyMsWord.store(Int64(latencyMs))
        }
        let loadEvent = decoderLoad.onOutput(nowUs: outputStreamUs)
        let shouldReport: Bool = if case .behindChanged = loadEvent {
            true
        } else {
            decoderLoad.isBehind
        }
        recordFrameLoss(frameNumber: info.frame, nowUs: nowUs)
        recordFrameRate(nowUs: nowUs)
        // Publish `firstPictureFlag` last so readers observing `hasFirstPicture == true`
        // are guaranteed to see the first frame's dimensions, decode time, and latency.
        firstPictureFlag.set(true)
        return shouldReport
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

    private func recordFrameRate(nowUs: UInt64) {
        if fpsWindowStartUs == 0 {
            fpsWindowStartUs = nowUs
        }
        fpsWindowFrames += 1
        let elapsedUs = nowUs &- fpsWindowStartUs
        if elapsedUs >= 1_000_000 {
            let measured = Int((UInt64(fpsWindowFrames) * 1_000_000 + elapsedUs / 2) / elapsedUs)
            fpsWord.store(Int64(measured))
            fpsWindowStartUs = nowUs
            fpsWindowFrames = 0
        }
    }

    func recordReceivedBitrate(bytes: Int, nowUs: UInt64) {
        if bitrateWindowStartUs == 0 {
            bitrateWindowStartUs = nowUs
        }
        bitrateWindowBytes &+= UInt64(max(0, bytes))
        let elapsedUs = nowUs &- bitrateWindowStartUs
        if elapsedUs >= 500_000 {
            let bits = bitrateWindowBytes &* 8
            let bps = (bits &* 1_000_000) / elapsedUs
            bitsPerSecondWord.store(Int64(bitPattern: bps))
            bitrateWindowStartUs = nowUs
            bitrateWindowBytes = 0
        }
    }

    private func recordFrameLoss(frameNumber: UInt32, nowUs: UInt64) {
        if lossWindowStartUs == 0 {
            lossWindowStartUs = nowUs
        }
        if lastDecodedFrameNumber > 0, frameNumber > lastDecodedFrameNumber &+ 1 {
            lossWindowLostFrames &+= UInt64(frameNumber &- lastDecodedFrameNumber &- 1)
        }
        if frameNumber > lastDecodedFrameNumber {
            lastDecodedFrameNumber = frameNumber
        }
        lossWindowShownFrames &+= 1
        let total = lossWindowShownFrames &+ lossWindowLostFrames
        if total > 0 {
            let tenths = (lossWindowLostFrames &* 1000 &+ total / 2) / total
            lossTenthsPercentWord.store(Int64(min(tenths, 1000)))
        }
        if (nowUs &- lossWindowStartUs) >= 2_000_000 {
            lossWindowStartUs = nowUs
            lossWindowShownFrames = 0
            lossWindowLostFrames = 0
        }
    }
}
