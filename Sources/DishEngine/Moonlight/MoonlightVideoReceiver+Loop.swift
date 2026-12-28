// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Darwin
import DishAtomics
import DishCore
import Foundation

// MARK: - Dedicated mediaReceive Loop

extension MoonlightVideoReceiver {

    struct LoopState {
        let fd: Int32
        let decoder: VideoToolboxDecoder
        let slabPool = FrameSlabPool(preallocate: 8, maxCount: 24, initialCapacity: 256 * 1024)
        let outputSlab = FrameSlab(initialCapacity: 512 * 1024)
        var current = MoonlightFrameAssembly()
        var hasCurrent = false
        var lastSubmittedFrame: UInt32 = 0
        var lastPingUs: UInt64 = 0
        var pingSeq: UInt32 = 0
        var lastDatagramUs: UInt64 = 0
        var fpsWindowStartUs: UInt64 = 0
        var fpsWindowFrames = 0
        var bitrateWindowStartUs: UInt64 = 0
        var bitrateWindowBytes: UInt64 = 0
        var framesShownWindow: UInt64 = 0
        var framesLostWindow: UInt64 = 0
        var lossWindowStartUs: UInt64 = 0
    }

    func runLoop() {
        if !config.initialHdr10 {
            frameMailbox.setHdrMetadata(nil)
        }
        guard let target = UdpControlTransport.resolveIPv4Sync(host: config.address, port: config.port),
              let fd = UdpControlTransport.openConnectedUdpSocket(
                  target: target,
                  serviceType: DISH_NET_SERVICE_VI,
                  receiveBufferBytes: Self.receiveBufferBytes
              ) else { return }
        defer { Darwin.close(fd) }

        let decoder = VideoToolboxDecoder(
            codec: config.codec,
            initialHdr10: config.initialHdr10,
            initialChroma444: config.chroma444,
            frameMailbox: frameMailbox,
            completions: completions,
            onEventReady: { [weak self] in self?.wake() }
        )
        defer { decoder.invalidate() }

        let batchBuf = UnsafeMutablePointer<UInt8>.allocate(capacity: Self.receiveBatchSize * Self.maxDatagramBytes)
        let batchLens = UnsafeMutablePointer<Int>.allocate(capacity: Self.receiveBatchSize)
        defer {
            batchBuf.deallocate()
            batchLens.deallocate()
        }

        var state = LoopState(fd: fd, decoder: decoder)
        state.lastDatagramUs = MediaUdpSocket.monotonicNowUs()
        sendPingIfDue(state: &state, nowUs: state.lastDatagramUs)

        while running.get() {
            autoreleasepool {
                pollAndDrainCycle(state: &state, batchBuf: batchBuf, batchLens: batchLens)
            }
        }
        state.current.recycleAll(pool: state.slabPool)
    }

    private func pollAndDrainCycle(
        state: inout LoopState,
        batchBuf: UnsafeMutablePointer<UInt8>,
        batchLens: UnsafeMutablePointer<Int>
    ) {
        var pfds = (
            pollfd(fd: state.fd, events: Int16(POLLIN), revents: 0),
            pollfd(fd: wakeReadFd, events: Int16(POLLIN), revents: 0)
        )
        let ready = withUnsafeMutablePointer(to: &pfds) { ptr in
            ptr.withMemoryRebound(to: pollfd.self, capacity: 2) {
                Darwin.poll($0, wakeReadFd >= 0 ? 2 : 1, 25)
            }
        }
        if ready > 0, wakeReadFd >= 0, (pfds.1.revents & Int16(POLLIN)) != 0 {
            drainWakePipe()
        }
        if ready > 0, (pfds.0.revents & Int16(POLLIN)) != 0 {
            drainBatch(state: &state, buf: batchBuf, lens: batchLens)
        }
        let nowUs = MediaUdpSocket.monotonicNowUs()
        drainCompletions(state: &state, nowUs: nowUs)
        sendPingIfDue(state: &state, nowUs: nowUs)
        if nowUs &- state.lastDatagramUs >= ScreenMediaConstants.streamStallNoticeUs {
            stalledFlag.set(true)
        }
    }

    private func drainBatch(
        state: inout LoopState,
        buf: UnsafeMutablePointer<UInt8>,
        lens: UnsafeMutablePointer<Int>
    ) {
        while running.get() {
            let count = Int(dish_udp_recv_batch(
                state.fd,
                buf,
                Self.maxDatagramBytes,
                UInt32(Self.receiveBatchSize),
                lens
            ))
            guard count > 0 else { break }
            let nowUs = MediaUdpSocket.monotonicNowUs()
            state.lastDatagramUs = nowUs
            stalledFlag.set(false)
            for idx in 0 ..< count {
                let len = lens[idx]
                guard len > 0 else { continue }
                acceptedDatagramsWord.fetchAddRelaxed(1)
                recordBitrate(bytes: len, state: &state, nowUs: nowUs)
                let raw = UnsafeRawBufferPointer(start: buf.advanced(by: idx * Self.maxDatagramBytes), count: len)
                handleDatagram(raw, state: &state, nowUs: nowUs)
            }
            if count < Self.receiveBatchSize {
                break
            }
        }
    }

    private func handleDatagram(_ raw: UnsafeRawBufferPointer, state: inout LoopState, nowUs: UInt64) {
        if let videoKey = config.videoKey, let opened = MoonlightVideoCrypto.openVideoDatagram(raw, key: videoKey) {
            opened.withUnsafeBytes { inner in
                ingestRtpVideo(inner, state: &state, nowUs: nowUs)
            }
            return
        }
        ingestRtpVideo(raw, state: &state, nowUs: nowUs)
    }

    private func ingestRtpVideo(_ raw: UnsafeRawBufferPointer, state: inout LoopState, nowUs: UInt64) {
        guard let rtp = MoonlightRtpHeader.parse(raw),
              let pkt = MoonlightVideoPacketHeader.parse(raw, offset: rtp.headerBytes),
              pkt.payloadOffset <= raw.count,
              let base = raw.baseAddress else { return }
        if state.hasCurrent, pkt.frameIndex < state.current.frameIndex {
            return
        }
        if !state.hasCurrent || pkt.frameIndex > state.current.frameIndex {
            if state.hasCurrent, !state.current.isComplete() {
                handleIncompleteFrameDrop(droppedFrame: state.current.frameIndex, nextFrame: pkt.frameIndex, state: &state)
            }
            state.current.reset(
                frameIndex: pkt.frameIndex,
                lastBlockIndex: pkt.lastBlockIndex,
                arrivalUs: nowUs,
                pool: state.slabPool
            )
            state.hasCurrent = true
        }
        let payloadLen = raw.count - pkt.payloadOffset
        let payload = UnsafeRawBufferPointer(start: base.advanced(by: pkt.payloadOffset), count: payloadLen)
        guard let block = blockFor(pkt: pkt, payloadBytes: payloadLen, state: &state) else { return }
        if pkt.hasFrameHeaderPrefix {
            state.current.block0HasFrameHeader = true
        }
        if block.insert(shardIndex: pkt.fecShardIndex, isParity: pkt.isParityShard, payload: payload) {
            state.current.packetsReceived += 1
            state.current.highestSeq = rtp.sequenceNumber
            state.current.fecPercentage = UInt8(clamping: pkt.fecPercentage)
            if pkt.isParityShard {
                state.current.parityReceived += 1
            } else {
                state.current.dataReceived += 1
            }
            if block.canAssemble, block.tryAssemble(), state.current.isComplete() {
                submitAssembledFrame(state: &state, nowUs: nowUs)
            }
        }
    }

    private func blockFor(
        pkt: MoonlightVideoPacketHeader,
        payloadBytes: Int,
        state: inout LoopState
    ) -> MoonlightVideoBlock? {
        if let existing = state.current.block(at: pkt.blockIndex) {
            return existing
        }
        let dataCount = max(1, pkt.fecDataShards)
        let shardBytes = max(config.packetSize, payloadBytes)
        let slab = state.slabPool.checkout(minBytes: dataCount * shardBytes)
        return state.current.activateBlock(
            at: pkt.blockIndex,
            dataShards: dataCount,
            shardSize: shardBytes,
            slab: slab
        )
    }

    private func submitAssembledFrame(state: inout LoopState, nowUs: UInt64) {
        let totalBytes = state.current.copyInto(state.outputSlab)
        let frameIdx = state.current.frameIndex
        state.lastSubmittedFrame = frameIdx
        state.decoder.submitDirect(
            frameNumber: frameIdx,
            buffer: state.outputSlab.bufferPointer(length: totalBytes),
            completeAtUs: nowUs,
            sendTimeUs: UInt32(truncatingIfNeeded: nowUs),
            captureAgeUs: 0,
            isHdr10: hdr10Flag.get(),
            isChroma444: config.chroma444
        )
        if state.current.parityReceived > 0 {
            let status = MoonlightInput.FrameFecStatus(
                frameIndex: frameIdx,
                highestReceivedSeq: state.current.highestSeq,
                nextContiguousSeq: state.current.highestSeq &+ 1,
                missingPacketsBeforeHighest: 0,
                totalDataPackets: UInt16(clamping: state.current.dataReceived),
                totalParityPackets: UInt16(clamping: state.current.parityReceived),
                receivedDataPackets: UInt16(clamping: state.current.dataReceived),
                receivedParityPackets: UInt16(clamping: state.current.parityReceived),
                fecPercentage: state.current.fecPercentage,
                multiFecBlockIndex: UInt8(clamping: state.current.lastBlockIndex)
            )
            sendControl(MoonlightInput.frameFecStatus(status))
        }
        state.current.recycleAll(pool: state.slabPool)
        state.hasCurrent = false
    }

    private func handleIncompleteFrameDrop(droppedFrame: UInt32, nextFrame: UInt32, state: inout LoopState) {
        state.framesLostWindow &+= 1
        telemetryStore.recordFrameDropped()
        if nextFrame > droppedFrame + 2 {
            sendControl(MoonlightInput.requestIdr())
        } else {
            sendControl(MoonlightInput.invalidateReferenceFrames(
                firstFrame: UInt64(droppedFrame),
                lastFrame: UInt64(max(droppedFrame, nextFrame &- 1))
            ))
        }
    }

    private func drainCompletions(state: inout LoopState, nowUs: UInt64) {
        while let event = completions.pop() {
            switch event {
            case let .decoded(_, _, _, _, decodeUs, _, _, width, height):
                widthWord.store(Int64(width))
                heightWord.store(Int64(height))
                decodeTenthsMsWord.store(Int64((max(0, decodeUs) + 50) / 100))
                telemetryStore.recordDecodeCompleted(decodeUs: decodeUs, pipelineUs: decodeUs + frameMailbox.lastRenderUs)
                recordFrameShown(state: &state, nowUs: nowUs)
                hasFirstPictureFlag.set(true)
            case .failed:
                telemetryStore.recordFrameDropped()
                state.decoder.reset()
                sendControl(MoonlightInput.requestIdr())
            }
        }
    }

    private func recordFrameShown(state: inout LoopState, nowUs: UInt64) {
        if state.fpsWindowStartUs == 0 {
            state.fpsWindowStartUs = nowUs
            state.lossWindowStartUs = nowUs
        }
        state.fpsWindowFrames += 1
        state.framesShownWindow &+= 1
        let elapsed = nowUs &- state.fpsWindowStartUs
        if elapsed >= 1_000_000 {
            let fps = Int((UInt64(state.fpsWindowFrames) * 1_000_000) / max(1, elapsed))
            fpsWord.store(Int64(fps))
            state.fpsWindowStartUs = nowUs
            state.fpsWindowFrames = 0
        }
        let lossElapsed = nowUs &- state.lossWindowStartUs
        if lossElapsed >= 1_000_000 {
            let total = state.framesShownWindow &+ state.framesLostWindow
            let tenths = total > 0 ? Int64((state.framesLostWindow * 1000) / total) : 0
            lossTenthsPercentWord.store(tenths)
            state.lossWindowStartUs = nowUs
            state.framesShownWindow = 0
            state.framesLostWindow = 0
        }
    }

    private func recordBitrate(bytes: Int, state: inout LoopState, nowUs: UInt64) {
        if state.bitrateWindowStartUs == 0 {
            state.bitrateWindowStartUs = nowUs
        }
        state.bitrateWindowBytes &+= UInt64(max(0, bytes))
        let elapsed = nowUs &- state.bitrateWindowStartUs
        if elapsed >= 1_000_000 {
            let bps = (state.bitrateWindowBytes * 8 * 1_000_000) / max(1, elapsed)
            bitsPerSecondWord.store(Int64(bitPattern: bps))
            state.bitrateWindowStartUs = nowUs
            state.bitrateWindowBytes = 0
        }
    }

    private func sendPingIfDue(state: inout LoopState, nowUs: UInt64) {
        guard state.lastPingUs == 0 || (nowUs &- state.lastPingUs) >= Self.pingIntervalUs else { return }
        state.lastPingUs = nowUs
        let datagram = MoonlightMediaPing.usable(config.pingPayload)
            ? MoonlightMediaPing.ssPing(payload: config.pingPayload, sequence: state.pingSeq)
            : MoonlightMediaPing.legacy
        state.pingSeq &+= 1
        datagram.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            _ = Darwin.send(state.fd, base, raw.count, MSG_DONTWAIT)
        }
    }

    private func drainWakePipe() {
        guard wakeReadFd >= 0 else { return }
        var scratch: UInt64 = 0
        while Darwin.read(wakeReadFd, &scratch, MemoryLayout<UInt64>.size) > 0 {}
    }
}
