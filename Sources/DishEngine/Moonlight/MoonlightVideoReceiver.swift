// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.
//
// Clean-room Moonlight / Sunshine / Apollo / Vibepollo / Wolf / Punktfunk
// RTP video receiver (`47998`): raw connected BSD UDP socket (`SO_NET_SERVICE_TYPE`
// `VI`, 4 MiB `SO_RCVBUF`, `recvmsg_x` 32-msg batch), 500 ms `X-SS-Ping-Payload`
// on the SAME socket, multi-block SIMD GF(2^8) Reed-Solomon FEC recovery into
// `FrameSlabPool`, `0x0301` RFI / `0x0302` IDR / `0x5502` LTR Ack control feedback,
// and direct zero-copy submission to `VideoToolboxDecoder` -> `ScreenFrameMailbox`.

import CryptoKit
import Darwin
import DishAtomics
import DishCore
import Foundation

/// Per-block partial shard buffer reusing a `FrameSlab` for zero-alloc RS recovery.
final class MoonlightVideoBlock {
    var dataShards = 0
    var shardSize = 0
    var dataReceived = 0
    var parityReceived = 0
    var totalBytes = 0
    var dataBits: [UInt64] = []
    var dataLengths: [Int] = []
    var parityRows: [UInt32] = []
    var parityOffsets: [Int] = []
    var slab: FrameSlab?
    var paritySlab = FrameSlab(initialCapacity: 64 * 1024)
    var parityUsedBytes = 0
    var assembled = false

    func reset(dataShards: Int, shardSize: Int, slab: FrameSlab) {
        self.dataShards = dataShards
        self.shardSize = shardSize
        dataReceived = 0
        parityReceived = 0
        totalBytes = 0
        let words = (dataShards + 63) / 64
        dataBits.removeAll(keepingCapacity: true)
        for _ in 0 ..< words {
            dataBits.append(0)
        }
        dataLengths.removeAll(keepingCapacity: true)
        for _ in 0 ..< dataShards {
            dataLengths.append(0)
        }
        parityRows.removeAll(keepingCapacity: true)
        parityOffsets.removeAll(keepingCapacity: true)
        parityUsedBytes = 0
        self.slab = slab
        assembled = false
    }

    func insert(shardIndex: Int, isParity: Bool, payload: UnsafeRawBufferPointer) -> Bool {
        guard !assembled, let slab, let srcBase = payload.baseAddress?.assumingMemoryBound(to: UInt8.self),
              dataShards > 0, shardSize > 0 else { return false }
        if !isParity {
            guard shardIndex >= 0, shardIndex < dataShards, !hasData(shardIndex) else { return false }
            let copyLen = min(payload.count, shardSize)
            let offset = shardIndex * shardSize
            slab.reserve(offset + shardSize)
            slab.pointer.advanced(by: offset).update(from: srcBase, count: copyLen)
            if copyLen < shardSize {
                slab.pointer.advanced(by: offset + copyLen).initialize(repeating: 0, count: shardSize - copyLen)
            }
            dataBits[shardIndex >> 6] |= 1 << (shardIndex & 63)
            dataLengths[shardIndex] = copyLen
            dataReceived += 1
            totalBytes += copyLen
            return true
        }
        let row = UInt32(max(0, shardIndex - dataShards))
        guard !parityRows.contains(row) else { return false }
        let offset = parityUsedBytes
        let copyLen = min(payload.count, shardSize)
        paritySlab.reserve(offset + shardSize)
        paritySlab.pointer.advanced(by: offset).update(from: srcBase, count: copyLen)
        if copyLen < shardSize {
            paritySlab.pointer.advanced(by: offset + copyLen).initialize(repeating: 0, count: shardSize - copyLen)
        }
        parityUsedBytes = offset + shardSize
        parityRows.append(row)
        parityOffsets.append(offset)
        parityReceived += 1
        return true
    }

    var canAssemble: Bool {
        dataShards > 0 && (dataReceived + parityReceived) >= dataShards
    }

    func tryAssemble() -> Bool {
        guard !assembled, canAssemble, let slab else { return assembled }
        if dataReceived == dataShards {
            assembled = true
            return true
        }
        guard recoverMissingShards(slab: slab) else { return false }
        for idx in 0 ..< dataShards where !hasData(idx) {
            dataLengths[idx] = shardSize
            totalBytes += shardSize
        }
        assembled = true
        return true
    }

    private func recoverMissingShards(slab: FrameSlab) -> Bool {
        var missingIndices: [Int] = []
        var presentMask: [UInt8] = Array(repeating: 0, count: dataShards)
        for idx in 0 ..< dataShards {
            if hasData(idx) {
                presentMask[idx] = 1
            } else {
                missingIndices.append(idx)
            }
        }
        guard parityRows.count >= missingIndices.count else { return false }
        var dataPtrs: [UnsafeMutablePointer<UInt8>] = []
        dataPtrs.reserveCapacity(dataShards)
        for idx in 0 ..< dataShards {
            dataPtrs.append(slab.pointer.advanced(by: idx * shardSize))
        }
        var parityPtrs: [UnsafePointer<UInt8>] = []
        parityPtrs.reserveCapacity(parityOffsets.count)
        for off in parityOffsets {
            parityPtrs.append(UnsafePointer<UInt8>(paritySlab.pointer.advanced(by: off)))
        }
        let rows = parityRows
        return dataPtrs.withUnsafeBufferPointer { dBuf in
            presentMask.withUnsafeBufferPointer { mBuf in
                parityPtrs.withUnsafeBufferPointer { pBuf in
                    rows.withUnsafeBufferPointer { rBuf in
                        guard let dBase = dBuf.baseAddress,
                              let mBase = mBuf.baseAddress,
                              let pBase = pBuf.baseAddress,
                              let rBase = rBuf.baseAddress else { return false }
                        return dish_rs_rebuild_block(
                            UInt32(dataShards),
                            shardSize,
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
    }

    private func hasData(_ index: Int) -> Bool {
        (dataBits[index >> 6] & (1 << (index & 63))) != 0
    }
}

/// Multi-block reassembly state for one Moonlight video frame (up to 4 FEC blocks).
final class MoonlightFrameAssembly {
    var frameIndex: UInt32 = 0
    var lastBlockIndex = 0
    var blocks: [Int: MoonlightVideoBlock] = [:]
    var firstArrivalUs: UInt64 = 0
    var highestSeq: UInt16 = 0
    var packetsReceived = 0
    var dataReceived = 0
    var parityReceived = 0
    var fecPercentage: UInt8 = 0

    func reset(frameIndex: UInt32, lastBlockIndex: Int, arrivalUs: UInt64, pool: FrameSlabPool) {
        recycleAll(pool: pool)
        self.frameIndex = frameIndex
        self.lastBlockIndex = lastBlockIndex
        firstArrivalUs = arrivalUs
        highestSeq = 0
        packetsReceived = 0
        dataReceived = 0
        parityReceived = 0
        fecPercentage = 0
    }

    func recycleAll(pool: FrameSlabPool) {
        for block in blocks.values {
            if let slab = block.slab {
                pool.recycle(slab)
                block.slab = nil
            }
        }
        blocks.removeAll(keepingCapacity: true)
    }

    func isComplete() -> Bool {
        guard blocks.count == lastBlockIndex + 1 else { return false }
        for idx in 0 ... lastBlockIndex {
            guard blocks[idx]?.assembled == true else { return false }
        }
        return true
    }

    /// Concatenates assembled blocks contiguously into `target` and returns byte length.
    func copyInto(_ target: FrameSlab) -> Int {
        var total = 0
        for idx in 0 ... lastBlockIndex {
            guard let block = blocks[idx], let slab = block.slab else { continue }
            for shardIdx in 0 ..< block.dataShards {
                let len = block.dataLengths[shardIdx]
                guard len > 0 else { continue }
                target.reserve(total + len)
                target.pointer.advanced(by: total).update(
                    from: slab.pointer.advanced(by: shardIdx * block.shardSize),
                    count: len
                )
                total += len
            }
        }
        return total
    }
}

/// Clean-room Moonlight RTP video receiver feeding `VideoToolboxDecoder` -> `ScreenFrameMailbox`.
final class MoonlightVideoReceiver: Sendable {
    static let receiveBatchSize = 32
    static let maxDatagramBytes = 2048
    static let pingIntervalUs: UInt64 = 500_000
    static let receiveBufferBytes: Int32 = 4 * 1024 * 1024

    struct Config: Sendable {
        let address: String
        let port: UInt16
        let pingPayload: String
        let codec: ScreenVideoCodec
        let width: Int
        let height: Int
        let fps: Int
        let initialHdr10: Bool
        let chroma444: Bool
        let videoKey: SymmetricKey?
    }

    let config: Config
    let frameMailbox: ScreenFrameMailbox
    let completions = DecodeCompletionRing()
    let telemetryStore: ScreenTelemetryStore
    let sendControl: @Sendable (Data) -> Void
    let running = AtomicBool(false)
    let hdr10Flag: AtomicBool
    let hasFirstPictureFlag = AtomicBool(false)
    let stalledFlag = AtomicBool(false)
    let widthWord: AtomicWord
    let heightWord: AtomicWord
    let fpsWord = AtomicWord.allocatePadded(0)
    let decodeTenthsMsWord = AtomicWord.allocatePadded(-1)
    let bitsPerSecondWord = AtomicWord.allocatePadded(0)
    let lossTenthsPercentWord = AtomicWord.allocatePadded(0)
    let acceptedDatagramsWord = AtomicWord.allocatePadded(0)
    let wakeReadFd: Int32
    let wakeWriteFd: Int32
    let stopped = DispatchGroup()
    let queue = ThreadRole.mediaReceive.queue(label: "dish.moonlight.videoReceive", qos: .userInteractive)

    init(
        config: Config,
        frameMailbox: ScreenFrameMailbox,
        telemetryStore: ScreenTelemetryStore,
        sendControl: @escaping @Sendable (Data) -> Void
    ) {
        self.config = config
        self.frameMailbox = frameMailbox
        self.telemetryStore = telemetryStore
        self.sendControl = sendControl
        hdr10Flag = AtomicBool(config.initialHdr10)
        widthWord = AtomicWord.allocatePadded(Int64(config.width))
        heightWord = AtomicWord.allocatePadded(Int64(config.height))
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
        widthWord.deallocatePadded()
        heightWord.deallocatePadded()
        fpsWord.deallocatePadded()
        decodeTenthsMsWord.deallocatePadded()
        bitsPerSecondWord.deallocatePadded()
        lossTenthsPercentWord.deallocatePadded()
        acceptedDatagramsWord.deallocatePadded()
    }

    func setHdr10(_ enabled: Bool) {
        hdr10Flag.set(enabled)
    }

    func start() {
        guard !running.getAndSet(true) else { return }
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
    }

    func wake() {
        guard wakeWriteFd >= 0 else { return }
        var byte: UInt8 = 1
        _ = Darwin.write(wakeWriteFd, &byte, 1)
    }

    func telemetrySnapshot(audioState: ScreenTelemetryAudioState, rttMs: Double?) -> ScreenMediaTelemetry {
        let hasFirst = hasFirstPictureFlag.get()
        let rawDecode = decodeTenthsMsWord.load()
        return ScreenMediaTelemetry(
            width: Int(widthWord.load()),
            height: Int(heightWord.load()),
            fps: Int(fpsWord.load()),
            latencyMs: rttMs.map { Int($0.rounded()) },
            decodeMs: rawDecode >= 0 ? Double(rawDecode) / 10.0 : nil,
            rttMs: rttMs,
            bitsPerSecond: UInt64(bitPattern: bitsPerSecondWord.load()),
            lossPercent: Double(lossTenthsPercentWord.load()) / 10.0,
            codec: config.codec,
            captureStrategy: nil,
            audioState: audioState,
            isStalled: stalledFlag.get(),
            isCaptureBlocked: false,
            hasFirstPicture: hasFirst,
            acceptedDatagrams: UInt64(bitPattern: acceptedDatagramsWord.load()),
            reportsSent: 0
        )
    }
}
