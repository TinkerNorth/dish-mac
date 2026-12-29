// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.
//
// `MediaSocketDelegate` entry points, wire message handling, REPORT construction,
// PING/PROBE_ACK sending, and decoder completion processing on `ScreenMediaSession`'s
// single `ThreadRole.mediaReceive` thread.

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

// MARK: - MediaSocketDelegate & Wire Dispatch

extension ScreenMediaSession {

    func mediaSocketPollTimeoutMs() -> Int32 {
        (wire.hasVideoOnLoop && pipeline.frameStore.hasUnreportedOverdueFrame) ? 1 : MediaUdpSocket.defaultPollIntervalMs
    }

    func mediaSocketDidReceive(_ datagram: UnsafeRawBufferPointer, nowUs: UInt64) {
        guard activeFlag.get() else { return }
        processPendingTrackConfig()
        guard let header = MediaCrypto.parseHeader(datagram), header.streamId == streamId,
              pipeline.replay.shouldAccept(header.packetNumber),
              let (_, inner) = try? MediaCrypto.openDatagram(
                  datagram, aead: config.aead, key: config.hostToClientKey, expectedStreamId: streamId
              ) else { return }
        let streamNowUs = nowUs &- wire.createdAtUs
        pipeline.replay.commit(header.packetNumber, nowUs: streamNowUs)
        wire.noteDatagramAccepted(nowUs: nowUs)
        telemetryStore.setStalled(false)
        telemetryStore.incrementAcceptedDatagrams()
        if let bps = metrics.recordReceivedBitrate(bytes: datagram.count, nowUs: nowUs) {
            telemetryStore.recordHudBitrateBps(bps)
        }
        if let rate = metrics.recordRateAndLoss(
            datagramBytes: datagram.count,
            nowUs: nowUs,
            highestPacket: pipeline.replay.highestPacket,
            receivedPackets: pipeline.replay.receivedPackets
        ) {
            telemetryStore.recordBitrateBps(rate.bitrateBps)
            if let ppm = rate.lossPerMillion {
                telemetryStore.recordLossPerMillion(ppm)
            }
        }
        handlePlaintext(inner, datagramBytes: datagram.count, nowUs: nowUs, streamNowUs: streamNowUs)
    }

    func mediaSocketDidTick(nowUs: UInt64) {
        guard activeFlag.get() else { return }
        processPendingTrackConfig()
        let streamNowUs = nowUs &- wire.createdAtUs
        drainDecodeCompletions(nowUs: nowUs, streamNowUs: streamNowUs)
        checkDecoderStall(streamNowUs: streamNowUs)
        checkPingCadence(nowUs: nowUs, streamNowUs: streamNowUs)
        checkPeriodicReport(nowUs: nowUs, streamNowUs: streamNowUs)
        checkLinkStall(nowUs: nowUs)
    }

    func drainDecodeCompletions(nowUs: UInt64, streamNowUs: UInt64) {
        var shouldReport = false
        while let event = completions.pop() {
            switch event {
            case let .decoded(generation, frame, completeAtUs, outputAtUs, decodeUs, sendTimeUs, captureAgeUs, width, height):
                guard wire.hasVideoOnLoop, let decoder = pipeline.videoDecoder, generation == decoder.currentGeneration else { continue }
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
                guard let decoder = pipeline.videoDecoder, generation == decoder.currentGeneration else { continue }
                wire.consecutiveDecodeFailures += 1
                telemetryStore.recordFrameDropped()
                decoder.reset()
                pipeline.frameStore.resetDecoderState()
                pipeline.decoderLoad.reset()
                shouldReport = true
                if wire.consecutiveDecodeFailures >= 8 {
                    config.callbacks.onFatalDecoderError()
                }
            }
        }
        if shouldReport {
            sendReport(nowUs: nowUs, streamNowUs: streamNowUs)
        }
    }

    func sendReport(nowUs: UInt64, streamNowUs: UInt64) {
        wire.lastReportSentUs = nowUs
        wire.completedSinceReport = 0
        pipeline.pathBehind.noteReportSent(atUs: streamNowUs)
        let (flags, gapFrame, needed) = currentReportGapAndFlags(streamNowUs: streamNowUs)
        let echo = wire.currentEchoFields(nowUs: nowUs)
        let report = ScreenReportPacket(
            flags: flags,
            ackFrame: wire.hasVideoOnLoop ? pipeline.frameStore.ackFrame : 0,
            ackMask: wire.hasVideoOnLoop ? pipeline.frameStore.ackMask : 0,
            highestFrame: wire.hasVideoOnLoop ? pipeline.frameStore.highestFrame : 0,
            highestPacket: UInt32(truncatingIfNeeded: pipeline.replay.highestPacket),
            receivedPackets: UInt32(truncatingIfNeeded: pipeline.replay.receivedPackets),
            echoSendTimeUs: echo.sendTimeUs,
            echoArrivalUs: echo.arrivalUs,
            holdUs: echo.holdUs,
            maxLossRun: pipeline.replay.maxLossRun(nowUs: streamNowUs),
            pipelineUs: wire.hasVideoOnLoop ? wire.lastPipelineUs : 0,
            decode10us: wire.hasVideoOnLoop ? pipeline.decoderLoad.decode10us(nowUs: streamNowUs) : 0,
            timing: wire.hasVideoOnLoop ? pipeline.frameStore.recentTiming : [],
            gapFrame: gapFrame,
            needed: needed
        )
        if sendPlaintext(ScreenWire.encodeReport(report)) {
            telemetryStore.incrementReportsSent()
        }
    }
}

// MARK: - Private Track Reconfiguration, Inbound Handlers & Cadence

private extension ScreenMediaSession {

    func processPendingTrackConfig() {
        guard let trackConfig = trackConfigMailbox.take() else { return }
        if let strategy = trackConfig.captureStrategy {
            telemetryStore.recordCaptureStrategy(strategy)
        }
        reconcileAudioTrackOnLoop(enabled: trackConfig.audioEnabled, channels: trackConfig.audioChannels)
        switch trackConfig.videoUpdate {
        case .unchanged:
            break
        case let .replace(spec):
            reconcileVideoTrackOnLoop(spec: spec)
        case let .merge(codec, width, height, fps, chroma):
            let merged = MediaTrackConfig.mergeVideoSpec(
                existing: wire.currentVideoSpec,
                codec: codec,
                width: width,
                height: height,
                fps: fps,
                chroma: chroma
            )
            reconcileVideoTrackOnLoop(spec: merged)
        }
    }

    func reconcileAudioTrackOnLoop(enabled: Bool, channels: Int) {
        let normalizedChannels = ScreenAudioPlayer.normalizeChannels(channels)
        // ERR-WIRE-16: keep the single persistent audio player and swap target channels atomically.
        if normalizedChannels != wire.audioChannelsOnLoop {
            wire.audioChannelsOnLoop = normalizedChannels
            pipeline.audioPlayer?.setTargetChannels(normalizedChannels)
        }
        guard enabled != wire.audioActiveOnLoop else { return }
        wire.audioActiveOnLoop = enabled
        if enabled {
            pipeline.audioPlayer?.startAsync(onOutputLost: config.callbacks.onAudioOutputLost)
        } else {
            pipeline.audioPlayer?.stopAsync()
        }
    }

    func reconcileVideoTrackOnLoop(spec: ScreenVideoStreamSpec?) {
        guard spec != wire.currentVideoSpec else { return }
        if let prev = wire.currentVideoSpec, let next = spec {
            wire.currentVideoSpec = next
            applyVideoTrackDimensions(next)
            telemetryStore.updateVideoTrack(next)
            guard prev.codec != next.codec || prev.chroma != next.chroma else { return }
            pipeline.videoDecoder?.retire()
            pipeline.videoDecoder = makeVideoDecoder(for: next)
            return
        }
        resetVideoTrackLoopState(spec: spec)
        wire.currentVideoSpec = spec
        if let video = spec {
            wire.hasVideoOnLoop = true
            hasVideoFlag.set(true)
            applyVideoTrackDimensions(video)
            pipeline.videoDecoder = makeVideoDecoder(for: video)
        } else {
            wire.hasVideoOnLoop = false
            hasVideoFlag.set(false)
            telemetryStore.recordDimensions(width: 0, height: 0)
            telemetryStore.recordCodec(nil)
        }
    }

    func applyVideoTrackDimensions(_ video: ScreenVideoStreamSpec) {
        wire.frameIntervalUs = UInt64(1_000_000 / max(1, video.fps))
        telemetryStore.recordDimensions(width: video.width, height: video.height)
    }

    func makeVideoDecoder(for video: ScreenVideoStreamSpec) -> VideoToolboxDecoder {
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

    func resetVideoTrackLoopState(spec: ScreenVideoStreamSpec?) {
        pipeline.videoDecoder?.retire()
        pipeline.videoDecoder = nil
        frameMailbox.clear()
        while completions.pop() != nil {}
        pipeline.frameStore.resetForColdTeardown()
        pipeline.frameStore = SimdFrameReassembler(maxFrameBytes: config.maxFrameBytes)
        pipeline.cursorAssembler.reset()
        pipeline.decoderLoad.reset()
        pipeline.pathBehind.reset()
        wire.resetVideoCounters()
        metrics.resetVideoMetrics()
        telemetryStore.resetVideoStats()
        telemetryStore.updateVideoTrack(spec)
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
            frameMailbox.publishCursor(pipeline.cursorAssembler.ingest(cursorPacket))
        }
    }

    func handlePong(_ pong: ScreenPongPacket, streamNowUs: UInt64) {
        pipeline.streamClock.recordPong(pong, receivedAtUs: streamNowUs)
        if let bestRtt = pipeline.streamClock.bestRttUs {
            telemetryStore.recordRttTenthsMs(Int64((bestRtt &+ 50) / 100))
        }
        if let rttUs = pipeline.streamClock.lastRttUs {
            telemetryStore.recordNetworkRttUs(rttUs)
        }
    }

    func handleVideoPacket(_ packet: ScreenVideoPacket, nowUs: UInt64, streamNowUs: UInt64) {
        guard wire.hasVideoOnLoop else { return }
        telemetryStore.setCaptureBlocked(false)
        wire.noteEcho(sendTimeUs: packet.sendTimeUs, nowUs: nowUs, streamNowUs: streamNowUs)
        if let jitterUs = metrics.recordVideoJitter(sendTimeUs: packet.sendTimeUs, arrivalUs: streamNowUs) {
            telemetryStore.recordJitterUs(jitterUs)
        }
        var shouldReport = pipeline.pathBehind.observeDatagram(
            arrivalUs: streamNowUs,
            sendTimeUs: packet.sendTimeUs,
            frameIntervalUs: wire.frameIntervalUs
        )
        let step = pipeline.frameStore.ingestVideo(packet, arrivalUs: streamNowUs)
        if step.completedCount > 0 {
            wire.completedSinceReport += step.completedCount
            if pipeline.pathBehind.isPathBehind || wire.completedSinceReport >= config.reportEveryFrames {
                shouldReport = true
            }
        }
        if step.newlyLateGap != nil {
            shouldReport = true
        }
        dispatchReadyFrames(pipeline.frameStore.readyFrames, nowUs: nowUs, streamNowUs: streamNowUs)
        pipeline.frameStore.clearReadyFrames()
        if shouldReport {
            sendReport(nowUs: nowUs, streamNowUs: streamNowUs)
        }
    }

    func handleAudioPacket(_ packet: ScreenAudioPacket, nowUs: UInt64, streamNowUs: UInt64) {
        wire.noteEcho(sendTimeUs: packet.sendTimeUs, nowUs: nowUs, streamNowUs: streamNowUs)
        if let declared = packet.flags.declaredChannels, declared != wire.audioChannelsOnLoop {
            wire.audioChannelsOnLoop = declared
            pipeline.audioPlayer?.setTargetChannels(declared)
        }
        if wire.audioActiveOnLoop {
            pipeline.audioPlayer?.enqueue(packet)
        }
    }

    func handleIdle(_ idle: ScreenIdlePacket, nowUs: UInt64, streamNowUs: UInt64) {
        wire.noteEcho(sendTimeUs: idle.sendTimeUs, nowUs: nowUs, streamNowUs: streamNowUs)
        telemetryStore.setCaptureBlocked(wire.hasVideoOnLoop && idle.state == .captureBlocked)
        guard wire.hasVideoOnLoop else { return }
        if pipeline.frameStore.ingestIdle(idle, arrivalUs: streamNowUs).newlyLateGap != nil {
            sendReport(nowUs: nowUs, streamNowUs: streamNowUs)
        }
    }

    func handleEnd(_ reason: ScreenEndReason) {
        guard !endedNotified.getAndSet(true) else { return }
        config.callbacks.onEnded(reason)
    }

    func dispatchReadyFrames(_ ready: [SlabReadyVideoFrame], nowUs: UInt64, streamNowUs: UInt64) {
        guard let videoDecoder = pipeline.videoDecoder else {
            for frame in ready {
                pipeline.frameStore.recycleSlab(frame.slab)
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
            if case .behindChanged = pipeline.decoderLoad.onSubmit(nowUs: streamNowUs) {
                reportNow = true
            }
            videoDecoder.submitDirect(
                frameNumber: frame.frame,
                buffer: frame.slab.bufferPointer(length: frame.byteCount),
                completeAtUs: frame.completeArrivalUs,
                frameIntervalUs: wire.frameIntervalUs,
                sendTimeUs: frame.sendTimeUs,
                captureAgeUs: frame.captureAgeUs,
                isHdr10: frame.isHdr10,
                isChroma444: frame.isChroma444
            )
            pipeline.frameStore.recycleSlab(frame.slab)
        }
        if reportNow {
            sendReport(nowUs: nowUs, streamNowUs: streamNowUs)
        }
    }

    func applyDecodedFrame(_ summary: DecodedFrameSummary, nowUs: UInt64, streamNowUs: UInt64) -> Bool {
        wire.consecutiveDecodeFailures = 0
        telemetryStore.recordDimensions(width: summary.width, height: summary.height)
        pipeline.frameStore.markDecoded(frame: summary.frame)
        let outputStreamUs = summary.outputAtUs >= wire.createdAtUs ? (summary.outputAtUs &- wire.createdAtUs) : streamNowUs
        let pipelineDelta = outputStreamUs >= summary.completeAtUs ? (outputStreamUs &- summary.completeAtUs) : 0
        wire.lastPipelineUs = UInt16(min(pipelineDelta, UInt64(UInt16.max)))
        let decode10 = pipeline.decoderLoad.decode10us(nowUs: outputStreamUs)
        let effectiveDecodeUs = decode10 > 0 ? UInt64(decode10) * 10 : pipelineDelta
        telemetryStore.recordDecodeTenthsMs(Int64((effectiveDecodeUs &+ 50) / 100))
        telemetryStore.recordDecodeCompleted(
            decodeUs: summary.decodeUs,
            pipelineUs: Int(min(pipelineDelta, UInt64(Int.max))) + frameMailbox.lastRenderUs
        )
        if let latencyMs = pipeline.streamClock.estimatedLatencyMs(
            sendTimeUs: summary.sendTimeUs,
            captureAgeUs: summary.captureAgeUs,
            displayedAtUs: outputStreamUs
        ) {
            telemetryStore.recordLatencyMs(latencyMs)
        }
        let loadEvent = pipeline.decoderLoad.onOutput(nowUs: outputStreamUs)
        if let lossTenths = metrics.recordFrameLoss(frameNumber: summary.frame, nowUs: nowUs) {
            telemetryStore.recordLossTenthsPercent(lossTenths)
        }
        if let fps = metrics.recordFrameRate(nowUs: nowUs) {
            telemetryStore.recordFps(fps)
        }
        telemetryStore.markFirstPicture()
        if case .behindChanged = loadEvent {
            return true
        }
        return pipeline.decoderLoad.isBehind
    }

    func checkDecoderStall(streamNowUs: UInt64) {
        guard wire.hasVideoOnLoop else { return }
        switch pipeline.decoderLoad.tick(nowUs: streamNowUs) {
        case .none:
            break
        case .behindChanged:
            sendReport(nowUs: MediaUdpSocket.monotonicNowUs(), streamNowUs: streamNowUs)
        case .stalled:
            pipeline.videoDecoder?.reset()
            pipeline.frameStore.resetDecoderState()
            pipeline.decoderLoad.reset()
            sendReport(nowUs: MediaUdpSocket.monotonicNowUs(), streamNowUs: streamNowUs)
        }
    }

    func checkPingCadence(nowUs: UInt64, streamNowUs: UInt64) {
        guard let seq = wire.pollPingSeq(nowUs: nowUs) else { return }
        sendPlaintext(ScreenWire.encodePing(ScreenPingPacket(seq: seq, clientTimeUs: streamNowUs)))
    }

    func checkPeriodicReport(nowUs: UInt64, streamNowUs: UInt64) {
        let elapsed = wire.lastReportSentUs == 0
            ? ScreenMediaConstants.reportPeriodicIntervalUs
            : (nowUs &- wire.lastReportSentUs)
        let newlyLate = wire.hasVideoOnLoop && pipeline.frameStore.pollLateGap(nowUs: streamNowUs) != nil
        if newlyLate || elapsed >= ScreenMediaConstants.reportPeriodicIntervalUs {
            sendReport(nowUs: nowUs, streamNowUs: streamNowUs)
        }
    }

    func checkLinkStall(nowUs: UInt64) {
        let stall = wire.evaluateLinkStall(nowUs: nowUs)
        if stall.isStalled {
            telemetryStore.setStalled(true)
        }
        if stall.needsRestRefresh {
            config.callbacks.onNeedsRestRefresh()
        }
    }

    func sendProbeAck(probeId: UInt16, datagramBytes: UInt16, token: Data) {
        sendPlaintext(ScreenWire.encodeProbeAck(
            ScreenProbeAckPacket(probeId: probeId, datagramBytes: datagramBytes, token: token)
        ))
    }

    func currentReportGapAndFlags(streamNowUs: UInt64) -> (flags: ScreenReportFlags, gapFrame: UInt32, needed: [UInt8]) {
        guard wire.hasVideoOnLoop else { return ([], 0, []) }
        var flags: ScreenReportFlags = []
        var gapFrame: UInt32 = 0
        var needed: [UInt8] = []
        if let late = pipeline.frameStore.currentLateGap(nowUs: streamNowUs) {
            flags.insert(.gap)
            gapFrame = late.gapFrame
            needed = late.needed
        }
        if pipeline.frameStore.needsKeyframe {
            flags.insert(.needKeyframe)
        }
        if pipeline.decoderLoad.isBehind {
            flags.insert(.behind)
        }
        return (flags, gapFrame, needed)
    }

    @discardableResult
    func sendPlaintext(_ plaintext: Data) -> Bool {
        let packetNumber = wire.nextPacketNumber()
        guard let sealed = try? MediaCrypto.sealDatagram(
            aead: config.aead,
            key: config.clientToHostKey,
            streamId: streamId,
            packetNumber: packetNumber,
            inner: plaintext
        ) else { return false }
        return sealed.withUnsafeBytes { raw in
            socket.send(raw, to: config.destination)
        }
    }
}
