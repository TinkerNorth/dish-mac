// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.
//
// Wire message handling, REPORT construction, PING/PROBE_ACK sending, and
// decoder completion processing on `ScreenMediaSession`'s single
// `ThreadRole.mediaReceive` thread.

import DishCore
import Foundation

extension ScreenMediaSession {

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
        if let rttUs = streamClock.bestRttUs {
            let oneWayMs = Int64((rttUs / 2 + 500) / 1000)
            latencyMsWord.store(oneWayMs)
        }
    }

    private func handleVideoPacket(_ packet: ScreenVideoPacket, nowUs: UInt64, streamNowUs: UInt64) {
        captureBlockedFlag.set(false)
        noteEcho(sendTimeUs: packet.sendTimeUs, nowUs: nowUs, streamNowUs: streamNowUs)
        var shouldReport = false
        if hasVideo, pathBehind.observeDatagram(arrivalUs: streamNowUs, sendTimeUs: packet.sendTimeUs, frameIntervalUs: frameIntervalUs) {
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
        if audioEnabledFlag.get() {
            audioPlayer?.enqueue(packet)
        }
    }

    private func handleIdle(_ idle: ScreenIdlePacket, nowUs: UInt64, streamNowUs: UInt64) {
        captureBlockedFlag.set(idle.state == .captureBlocked)
        noteEcho(sendTimeUs: idle.sendTimeUs, nowUs: nowUs, streamNowUs: streamNowUs)
        let step = frameStore.ingestIdle(idle, arrivalUs: streamNowUs)
        if hasVideo, step.newlyLateGap != nil {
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
                bytes: [UInt8](frame.data),
                completeAtUs: frame.completeArrivalUs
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
            case let .decoded(frame, completeAtUs, outputAtUs, width, height):
                consecutiveDecodeFailures = 0
                widthWord.store(Int64(width))
                heightWord.store(Int64(height))
                firstPictureFlag.set(true)
                frameStore.markDecoded(frame: frame)
                let outputStreamUs = outputAtUs >= createdAtUs ? (outputAtUs &- createdAtUs) : streamNowUs
                let pipelineDelta = outputStreamUs >= completeAtUs ? (outputStreamUs &- completeAtUs) : 0
                lastPipelineUs = UInt16(min(pipelineDelta, UInt64(UInt16.max)))
                let loadEvent = decoderLoad.onOutput(nowUs: outputStreamUs)
                if case .behindChanged = loadEvent {
                    shouldReport = true
                } else if decoderLoad.isBehind {
                    shouldReport = true
                }
                recordFrameRate(nowUs: nowUs)
                callbacks.onFrameChanged()
            case .failed:
                consecutiveDecodeFailures += 1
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

    func checkDecoderStall(streamNowUs: UInt64) {
        guard hasVideo else { return }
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
        let newlyLate = hasVideo && frameStore.pollLateGap(nowUs: streamNowUs) != nil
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
            ackFrame: hasVideo ? frameStore.ackFrame : 0,
            ackMask: hasVideo ? frameStore.ackMask : 0,
            highestFrame: hasVideo ? frameStore.highestFrame : 0,
            highestPacket: UInt32(truncatingIfNeeded: replay.highestPacket),
            receivedPackets: UInt32(truncatingIfNeeded: replay.receivedPackets),
            echoSendTimeUs: echo.sendTimeUs,
            echoArrivalUs: echo.arrivalUs,
            holdUs: echo.holdUs,
            maxLossRun: replay.maxLossRun(nowUs: streamNowUs),
            pipelineUs: hasVideo ? lastPipelineUs : 0,
            decode10us: hasVideo ? decoderLoad.decode10us(nowUs: streamNowUs) : 0,
            timing: hasVideo ? frameStore.recentTiming : [],
            gapFrame: gapFrame,
            needed: needed
        )
        if sendPlaintext(ScreenWire.encodeReport(report)) {
            reportsSentWord.fetchAddRelaxed(1)
        }
    }

    private func currentReportGapAndFlags(streamNowUs: UInt64) -> (flags: ScreenReportFlags, gapFrame: UInt32, needed: [UInt8]) {
        guard hasVideo else { return ([], 0, []) }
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
}
