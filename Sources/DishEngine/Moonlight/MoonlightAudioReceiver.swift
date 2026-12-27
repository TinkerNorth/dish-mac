// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.
//
// Clean-room Moonlight / Sunshine / Apollo / Vibepollo / Wolf / Punktfunk
// RTP audio receiver (`48000`): raw connected BSD UDP socket (`SO_NET_SERVICE_TYPE`
// `VI`, `recvmsg_x` batch), 500 ms `X-SS-Ping-Payload` on the SAME socket,
// RS(6,4) GF(2^8) SIMD audio FEC recovery, optional AES-128-CBC decryption,
// and direct 5 ms Opus (2.0 / 5.1 / 7.1) handoff into `ScreenAudioPlayer`.

import Darwin
import DishAtomics
import DishCore
import Foundation

/// RS(6,4) FEC block state for 4 consecutive RTP audio packets + 2 parity shards.
private final class AudioFecBlock {
    static let dataCount = MoonlightAudioFecHeader.dataShards
    static let maxPayloadBytes = 1024

    var baseSeq: UInt16 = 0
    var active = false
    var maxShardLen = 0
    var presentMask: [UInt8] = Array(repeating: 0, count: dataCount)
    var dataBuffers: [UnsafeMutablePointer<UInt8>]
    var dataLengths: [Int] = Array(repeating: 0, count: dataCount)
    var parityRows: [UInt32] = []
    var parityBuffers: [UnsafeMutablePointer<UInt8>]

    init() {
        dataBuffers = (0 ..< Self.dataCount).map { _ in UnsafeMutablePointer<UInt8>.allocate(capacity: Self.maxPayloadBytes) }
        parityBuffers = (0 ..< MoonlightAudioFecHeader.parityShards).map { _ in
            UnsafeMutablePointer<UInt8>.allocate(capacity: Self.maxPayloadBytes)
        }
    }

    deinit {
        for ptr in dataBuffers {
            ptr.deallocate()
        }
        for ptr in parityBuffers {
            ptr.deallocate()
        }
    }

    func reset(baseSeq: UInt16) {
        self.baseSeq = baseSeq
        active = true
        maxShardLen = 0
        for idx in 0 ..< Self.dataCount {
            presentMask[idx] = 0
            dataLengths[idx] = 0
        }
        parityRows.removeAll(keepingCapacity: true)
    }

    func storeData(offset: Int, bytes: UnsafeRawBufferPointer) {
        guard offset >= 0, offset < Self.dataCount,
              let src = bytes.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return }
        let len = min(bytes.count, Self.maxPayloadBytes)
        dataBuffers[offset].update(from: src, count: len)
        if len < Self.maxPayloadBytes {
            dataBuffers[offset].advanced(by: len).initialize(repeating: 0, count: Self.maxPayloadBytes - len)
        }
        presentMask[offset] = 1
        dataLengths[offset] = len
        if len > maxShardLen {
            maxShardLen = len
        }
    }

    func storeParity(shardIndex: Int, bytes: UnsafeRawBufferPointer) {
        guard shardIndex >= 0, shardIndex < MoonlightAudioFecHeader.parityShards,
              let src = bytes.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return }
        let row = UInt32(shardIndex)
        guard !parityRows.contains(row) else { return }
        let slot = parityRows.count
        let len = min(bytes.count, Self.maxPayloadBytes)
        parityBuffers[slot].update(from: src, count: len)
        if len < Self.maxPayloadBytes {
            parityBuffers[slot].advanced(by: len).initialize(repeating: 0, count: Self.maxPayloadBytes - len)
        }
        parityRows.append(row)
        if len > maxShardLen {
            maxShardLen = len
        }
    }

    /// Rebuilds any missing audio data shards in place when `dataPresent + parity >= 4`.
    func recoverMissing() -> [(seq: UInt16, data: Data)] {
        let missing = (0 ..< Self.dataCount).filter { presentMask[$0] == 0 }
        guard !missing.isEmpty, parityRows.count >= missing.count, maxShardLen > 0 else { return [] }
        let parityPtrs = (0 ..< parityRows.count).map { UnsafePointer<UInt8>(parityBuffers[$0]) }
        let ok = dataBuffers.withUnsafeBufferPointer { dBuf in
            presentMask.withUnsafeBufferPointer { mBuf in
                parityPtrs.withUnsafeBufferPointer { pBuf in
                    parityRows.withUnsafeBufferPointer { rBuf in
                        guard let dBase = dBuf.baseAddress,
                              let mBase = mBuf.baseAddress,
                              let pBase = pBuf.baseAddress,
                              let rBase = rBuf.baseAddress else { return false }
                        return dish_rs_rebuild_block(
                            UInt32(Self.dataCount),
                            maxShardLen,
                            dBase,
                            mBase,
                            UInt32(parityRows.count),
                            pBase,
                            rBase
                        )
                    }
                }
            }
        }
        guard ok else { return [] }
        var recovered: [(seq: UInt16, data: Data)] = []
        for idx in missing {
            presentMask[idx] = 1
            dataLengths[idx] = maxShardLen
            recovered.append((baseSeq &+ UInt16(idx), Data(bytes: dataBuffers[idx], count: maxShardLen)))
        }
        return recovered
    }
}

/// Clean-room Moonlight RTP audio receiver feeding 5 ms Opus directly into `ScreenAudioPlayer`.
final class MoonlightAudioReceiver: Sendable {
    private static let receiveBatchSize = 32
    private static let maxDatagramBytes = 1536
    private static let pingIntervalUs: UInt64 = 500_000

    struct Config: Sendable {
        let address: String
        let port: UInt16
        let pingPayload: String
        let channels: Int
        let rikey: Data
        let rikeyId: Int32
        let encrypted: Bool
    }

    private let config: Config
    private let audioPlayer: ScreenAudioPlayer
    private let onOutputLost: @Sendable () -> Void
    private let running = AtomicBool(false)
    private let mutedFlag = AtomicBool(false)
    private let wakeReadFd: Int32
    private let wakeWriteFd: Int32
    private let stopped = DispatchGroup()
    private let queue = ThreadRole.mediaReceive.queue(label: "dish.moonlight.audioReceive", qos: .userInteractive)

    init(
        config: Config,
        audioPlayer: ScreenAudioPlayer? = nil,
        onOutputLost: @escaping @Sendable () -> Void = {}
    ) {
        self.config = config
        self.audioPlayer = audioPlayer ?? ScreenAudioPlayer(channels: config.channels)
        self.onOutputLost = onOutputLost
        let (readFd, writeFd) = openNonBlockingWakePipe()
        wakeReadFd = readFd
        wakeWriteFd = writeFd
    }

    deinit {
        stop()
        if wakeReadFd >= 0 {
            Darwin.close(wakeReadFd)
        }
        if wakeWriteFd >= 0 {
            Darwin.close(wakeWriteFd)
        }
    }

    func setMuted(_ muted: Bool) {
        mutedFlag.set(muted)
    }

    var isMuted: Bool {
        mutedFlag.get()
    }

    func start() {
        guard !running.getAndSet(true) else { return }
        audioPlayer.startAsync(onOutputLost: onOutputLost)
        let group = stopped
        group.enter()
        queue.async { [self] in
            defer { group.leave() }
            runLoop()
        }
    }

    func stop() {
        guard running.getAndSet(false) else { return }
        wake()
        _ = stopped.wait(timeout: .now() + 1.0)
        audioPlayer.stopAsync()
    }

    private func wake() {
        guard wakeWriteFd >= 0 else { return }
        var byte: UInt8 = 1
        _ = Darwin.write(wakeWriteFd, &byte, 1)
    }

    private func runLoop() {
        guard let target = UdpControlTransport.resolveIPv4Sync(host: config.address, port: config.port),
              let fd = UdpControlTransport.openConnectedUdpSocket(
                  target: target,
                  serviceType: DISH_NET_SERVICE_VI,
                  receiveBufferBytes: 512 * 1024
              ) else { return }
        defer { Darwin.close(fd) }

        let batchBuf = UnsafeMutablePointer<UInt8>.allocate(capacity: Self.receiveBatchSize * Self.maxDatagramBytes)
        let batchLens = UnsafeMutablePointer<Int>.allocate(capacity: Self.receiveBatchSize)
        let decryptScratch = UnsafeMutableRawBufferPointer.allocate(byteCount: Self.maxDatagramBytes, alignment: 16)
        defer {
            batchBuf.deallocate()
            batchLens.deallocate()
            decryptScratch.deallocate()
        }

        let fecBlock = AudioFecBlock()
        var lastPingUs: UInt64 = 0
        var pingSeq: UInt32 = 0
        sendPing(fd: fd, seq: &pingSeq, lastPingUs: &lastPingUs, nowUs: MediaUdpSocket.monotonicNowUs())

        while running.get() {
            autoreleasepool {
                var pfds = (
                    pollfd(fd: fd, events: Int16(POLLIN), revents: 0),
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
                    drainBatch(fd: fd, buf: batchBuf, lens: batchLens, fec: fecBlock, decryptScratch: decryptScratch)
                }
                sendPing(fd: fd, seq: &pingSeq, lastPingUs: &lastPingUs, nowUs: MediaUdpSocket.monotonicNowUs())
            }
        }
    }

    private func drainBatch(
        fd: Int32,
        buf: UnsafeMutablePointer<UInt8>,
        lens: UnsafeMutablePointer<Int>,
        fec: AudioFecBlock,
        decryptScratch: UnsafeMutableRawBufferPointer
    ) {
        while running.get() {
            let count = Int(dish_udp_recv_batch(
                fd,
                buf,
                Self.maxDatagramBytes,
                UInt32(Self.receiveBatchSize),
                lens
            ))
            guard count > 0 else { break }
            for idx in 0 ..< count {
                let len = lens[idx]
                guard len > 0 else { continue }
                let raw = UnsafeRawBufferPointer(start: buf.advanced(by: idx * Self.maxDatagramBytes), count: len)
                ingestAudioDatagram(raw, fec: fec, decryptScratch: decryptScratch)
            }
            if count < Self.receiveBatchSize {
                break
            }
        }
    }

    private func ingestAudioDatagram(
        _ raw: UnsafeRawBufferPointer,
        fec: AudioFecBlock,
        decryptScratch: UnsafeMutableRawBufferPointer
    ) {
        guard let rtp = MoonlightRtpHeader.parse(raw),
              let base = raw.baseAddress else { return }
        if rtp.payloadType == MoonlightRtpHeader.audioFecPayloadType {
            guard let fecHdr = MoonlightAudioFecHeader.parse(raw, offset: rtp.headerBytes),
                  fecHdr.payloadOffset < raw.count else { return }
            if !fec.active || fec.baseSeq != fecHdr.baseSequenceNumber {
                fec.reset(baseSeq: fecHdr.baseSequenceNumber)
            }
            let payload = UnsafeRawBufferPointer(
                start: base.advanced(by: fecHdr.payloadOffset),
                count: raw.count - fecHdr.payloadOffset
            )
            fec.storeParity(shardIndex: fecHdr.shardIndex, bytes: payload)
            for recovered in fec.recoverMissing() {
                recovered.data.withUnsafeBytes { rawRec in
                    deliverAudioPayload(rawRec, seq: recovered.seq, decryptScratch: decryptScratch)
                }
            }
            return
        }
        guard rtp.payloadType == MoonlightRtpHeader.audioPayloadType, rtp.headerBytes < raw.count else { return }
        let payload = UnsafeRawBufferPointer(start: base.advanced(by: rtp.headerBytes), count: raw.count - rtp.headerBytes)
        let blockBase = rtp.sequenceNumber & ~UInt16(AudioFecBlock.dataCount - 1)
        if !fec.active || fec.baseSeq != blockBase {
            fec.reset(baseSeq: blockBase)
        }
        fec.storeData(offset: Int(rtp.sequenceNumber &- blockBase), bytes: payload)
        deliverAudioPayload(payload, seq: rtp.sequenceNumber, decryptScratch: decryptScratch)
    }

    private func deliverAudioPayload(
        _ payload: UnsafeRawBufferPointer,
        seq: UInt16,
        decryptScratch: UnsafeMutableRawBufferPointer
    ) {
        guard !mutedFlag.get(), !payload.isEmpty else { return }
        let opusData: Data
        if config.encrypted {
            guard let outLen = MoonlightAudioCrypto.decryptCbc(
                ciphertext: payload,
                rikey: config.rikey,
                rikeyId: config.rikeyId,
                rtpSequence: seq,
                into: decryptScratch
            ), let outBase = decryptScratch.baseAddress else { return }
            opusData = Data(bytes: outBase, count: outLen)
        } else {
            guard let base = payload.baseAddress else { return }
            opusData = Data(bytes: base, count: payload.count)
        }
        audioPlayer.enqueue(ScreenAudioPacket(
            flags: [],
            seq: UInt32(seq),
            sendTimeUs: UInt32(truncatingIfNeeded: MediaUdpSocket.monotonicNowUs()),
            captureAgeUs: 0,
            primary: opusData
        ))
    }

    private func sendPing(fd: Int32, seq: inout UInt32, lastPingUs: inout UInt64, nowUs: UInt64) {
        guard lastPingUs == 0 || (nowUs &- lastPingUs) >= Self.pingIntervalUs else { return }
        lastPingUs = nowUs
        let datagram = MoonlightMediaPing.usable(config.pingPayload)
            ? MoonlightMediaPing.ssPing(payload: config.pingPayload, sequence: seq)
            : MoonlightMediaPing.legacy
        seq &+= 1
        datagram.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            _ = Darwin.send(fd, base, raw.count, MSG_DONTWAIT)
        }
    }

    private func drainWakePipe() {
        guard wakeReadFd >= 0 else { return }
        var scratch: UInt64 = 0
        while Darwin.read(wakeReadFd, &scratch, MemoryLayout<UInt64>.size) > 0 {}
    }
}
