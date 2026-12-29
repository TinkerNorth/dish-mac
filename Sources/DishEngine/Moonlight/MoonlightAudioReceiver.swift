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

/// Unwraps 16-bit RTP audio sequence numbers into a monotonic 32-bit sequence
/// using signed 16-bit rollover arithmetic so streams never stall at 5m27s (65,536 pkts).
struct RtpSequenceUnwrapper: Sendable {
    private var initialized = false
    private var lastRtpSeq: UInt16 = 0
    private var unwrapped: UInt32 = 0

    mutating func unwrap(_ seq: UInt16) -> UInt32 {
        if !initialized {
            initialized = true
            lastRtpSeq = seq
            unwrapped = UInt32(seq)
            return unwrapped
        }
        let delta = Int16(bitPattern: seq &- lastRtpSeq)
        let candidate = unwrapped &+ UInt32(bitPattern: Int32(delta))
        if delta > 0 {
            lastRtpSeq = seq
            unwrapped = candidate
        }
        return candidate
    }
}

/// RS(6,4) systematic Vandermonde FEC block state for 4 RTP audio packets + 2 parity shards.
/// Uses an 8-slot modular recent-data ring so non-zero `baseSequence % 4` alignments
/// and `UInt16` wraparound recover losslessly (`APP-EDGE-13`, zero steady-state heap allocs).
final class AudioFecBlock {
    static let dataCount = MoonlightAudioFecHeader.dataShards
    static let recentRingCount = 8
    static let maxPayloadBytes = 1024

    var baseSeq: UInt16 = 0
    var active = false
    var maxShardLen = 0
    var presentMask: [UInt8] = Array(repeating: 0, count: dataCount)
    var dataBuffers: [UnsafeMutablePointer<UInt8>]
    var dataLengths: [Int] = Array(repeating: 0, count: dataCount)
    var parityRows: [UInt32] = []
    var parityBuffers: [UnsafeMutablePointer<UInt8>]
    private var recentSeqs: [UInt16] = Array(repeating: 0, count: recentRingCount)
    private var recentValid: [Bool] = Array(repeating: false, count: recentRingCount)
    private var recentLengths: [Int] = Array(repeating: 0, count: recentRingCount)
    private var recentBuffers: [UnsafeMutablePointer<UInt8>]
    private var parityPtrsScratch: [UnsafePointer<UInt8>]
    private var missingScratch: [Int] = []

    init() {
        dataBuffers = (0 ..< Self.dataCount).map { _ in UnsafeMutablePointer<UInt8>.allocate(capacity: Self.maxPayloadBytes) }
        parityBuffers = (0 ..< MoonlightAudioFecHeader.parityShards).map { _ in
            UnsafeMutablePointer<UInt8>.allocate(capacity: Self.maxPayloadBytes)
        }
        recentBuffers = (0 ..< Self.recentRingCount).map { _ in
            UnsafeMutablePointer<UInt8>.allocate(capacity: Self.maxPayloadBytes)
        }
        parityPtrsScratch = parityBuffers.map { UnsafePointer<UInt8>($0) }
        missingScratch.reserveCapacity(Self.dataCount)
    }

    deinit {
        for ptr in dataBuffers {
            ptr.deallocate()
        }
        for ptr in parityBuffers {
            ptr.deallocate()
        }
        for ptr in recentBuffers {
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

    /// Records an incoming audio data RTP packet into the 8-slot recent ring and,
    /// when an active FEC block covers `seq`, into its matching block slot.
    func recordDataPacket(seq: UInt16, bytes: UnsafeRawBufferPointer) {
        guard let src = bytes.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return }
        let len = min(bytes.count, Self.maxPayloadBytes)
        let ringIdx = Int(seq) & (Self.recentRingCount - 1)
        recentBuffers[ringIdx].update(from: src, count: len)
        recentSeqs[ringIdx] = seq
        recentValid[ringIdx] = true
        recentLengths[ringIdx] = len
        if active {
            let delta = Int(Int16(bitPattern: seq &- baseSeq))
            if delta >= 0, delta < Self.dataCount {
                storeData(offset: delta, bytes: bytes)
            }
        }
    }

    /// Anchors (or switches) the active FEC block to `newBaseSeq` and hydrates any
    /// already-received data shards in `[newBaseSeq, newBaseSeq + 4)` from the recent ring.
    func anchorToParityBase(_ newBaseSeq: UInt16) {
        guard !active || baseSeq != newBaseSeq else { return }
        reset(baseSeq: newBaseSeq)
        for offset in 0 ..< Self.dataCount {
            let expectedSeq = newBaseSeq &+ UInt16(offset)
            let ringIdx = Int(expectedSeq) & (Self.recentRingCount - 1)
            guard recentValid[ringIdx], recentSeqs[ringIdx] == expectedSeq else { continue }
            let buf = UnsafeRawBufferPointer(start: recentBuffers[ringIdx], count: recentLengths[ringIdx])
            storeData(offset: offset, bytes: buf)
        }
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

    /// Rebuilds any missing audio data shards in place using Moonlight/Sunshine
    /// systematic Vandermonde RS(6,4) when `dataPresent + parity >= 4` (zero heap allocs).
    func recoverMissing(_ emit: (UInt16, UnsafeRawBufferPointer) -> Void) {
        missingScratch.removeAll(keepingCapacity: true)
        for idx in 0 ..< Self.dataCount where presentMask[idx] == 0 {
            missingScratch.append(idx)
        }
        guard !missingScratch.isEmpty, parityRows.count >= missingScratch.count, maxShardLen > 0 else { return }
        let ok = dataBuffers.withUnsafeBufferPointer { dBuf in
            presentMask.withUnsafeBufferPointer { mBuf in
                parityPtrsScratch.withUnsafeBufferPointer { pBuf in
                    parityRows.withUnsafeBufferPointer { rBuf in
                        guard let dBase = dBuf.baseAddress,
                              let mBase = mBuf.baseAddress,
                              let pBase = pBuf.baseAddress,
                              let rBase = rBuf.baseAddress else { return false }
                        return dish_rs_rebuild_block_vandermonde(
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
        guard ok else { return }
        for idx in missingScratch {
            presentMask[idx] = 1
            dataLengths[idx] = maxShardLen
            let buf = UnsafeRawBufferPointer(start: dataBuffers[idx], count: maxShardLen)
            emit(baseSeq &+ UInt16(idx), buf)
        }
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
        audioPlayer.setLocalMuted(muted)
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

    /// Non-blocking signal telling the receive loop to exit immediately.
    func requestStop() {
        if running.getAndSet(false) {
            wake()
        }
    }

    func stop() {
        requestStop()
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
        var seqUnwrapper = RtpSequenceUnwrapper()
        var lastPingUs: UInt64 = 0
        var pingSeq: UInt32 = 0
        sendPing(fd: fd, seq: &pingSeq, lastPingUs: &lastPingUs, nowUs: MediaUdpSocket.monotonicNowUs())

        while running.get() {
            autoreleasepool {
                if pollSocketReadable(fd: fd) {
                    drainBatch(
                        fd: fd,
                        buf: batchBuf,
                        lens: batchLens,
                        fec: fecBlock,
                        seqUnwrapper: &seqUnwrapper,
                        decryptScratch: decryptScratch
                    )
                }
                sendPing(fd: fd, seq: &pingSeq, lastPingUs: &lastPingUs, nowUs: MediaUdpSocket.monotonicNowUs())
            }
        }
    }

    private func pollSocketReadable(fd: Int32) -> Bool {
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
        return ready > 0 && (pfds.0.revents & Int16(POLLIN)) != 0
    }

    private func drainBatch(
        fd: Int32,
        buf: UnsafeMutablePointer<UInt8>,
        lens: UnsafeMutablePointer<Int>,
        fec: AudioFecBlock,
        seqUnwrapper: inout RtpSequenceUnwrapper,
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
                ingestAudioDatagram(raw, fec: fec, seqUnwrapper: &seqUnwrapper, decryptScratch: decryptScratch)
            }
            if count < Self.receiveBatchSize {
                break
            }
        }
    }

    private func ingestAudioDatagram(
        _ raw: UnsafeRawBufferPointer,
        fec: AudioFecBlock,
        seqUnwrapper: inout RtpSequenceUnwrapper,
        decryptScratch: UnsafeMutableRawBufferPointer
    ) {
        guard let rtp = MoonlightRtpHeader.parse(raw),
              let base = raw.baseAddress else { return }
        if rtp.payloadType == MoonlightRtpHeader.audioFecPayloadType {
            guard let fecHdr = MoonlightAudioFecHeader.parse(raw, offset: rtp.headerBytes),
                  fecHdr.payloadOffset < raw.count else { return }
            fec.anchorToParityBase(fecHdr.baseSequenceNumber)
            let payload = UnsafeRawBufferPointer(
                start: base.advanced(by: fecHdr.payloadOffset),
                count: raw.count - fecHdr.payloadOffset
            )
            fec.storeParity(shardIndex: fecHdr.shardIndex, bytes: payload)
            fec.recoverMissing { recoveredSeq, rawRec in
                deliverAudioPayload(rawRec, seq: recoveredSeq, seqUnwrapper: &seqUnwrapper, decryptScratch: decryptScratch)
            }
            return
        }
        guard rtp.payloadType == MoonlightRtpHeader.audioPayloadType, rtp.headerBytes < raw.count else { return }
        let payload = UnsafeRawBufferPointer(start: base.advanced(by: rtp.headerBytes), count: raw.count - rtp.headerBytes)
        fec.recordDataPacket(seq: rtp.sequenceNumber, bytes: payload)
        deliverAudioPayload(payload, seq: rtp.sequenceNumber, seqUnwrapper: &seqUnwrapper, decryptScratch: decryptScratch)
    }

    private func deliverAudioPayload(
        _ payload: UnsafeRawBufferPointer,
        seq: UInt16,
        seqUnwrapper: inout RtpSequenceUnwrapper,
        decryptScratch: UnsafeMutableRawBufferPointer
    ) {
        // APP-EDGE-14: keep feeding ScreenAudioPlayer / DishAudioRing while locally muted so
        // CoreAudio ring advances with zero underruns and instant click-free unmute!
        guard !payload.isEmpty else { return }
        let unwrappedSeq = seqUnwrapper.unwrap(seq)
        let nowUs = UInt32(truncatingIfNeeded: MediaUdpSocket.monotonicNowUs())
        if config.encrypted {
            guard let outLen = MoonlightAudioCrypto.decryptCbc(
                ciphertext: payload,
                rikey: config.rikey,
                rikeyId: config.rikeyId,
                rtpSequence: seq,
                into: decryptScratch
            ), let outBase = decryptScratch.baseAddress else { return }
            let rawOpus = UnsafeRawBufferPointer(start: outBase, count: outLen)
            audioPlayer.enqueueRaw(seq: unwrappedSeq, sendTimeUs: nowUs, primary: rawOpus)
        } else {
            audioPlayer.enqueueRaw(seq: unwrappedSeq, sendTimeUs: nowUs, primary: payload)
        }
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
