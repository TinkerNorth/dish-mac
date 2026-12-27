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

/// Per-block partial shard buffer reusing a `FrameSlab` and preallocated scratch
/// arrays for zero-alloc systematic Vandermonde RS recovery.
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
    var recoveredShard0 = false
    private var presentMaskScratch: [UInt8] = []
    private var dataPtrsScratch: [UnsafeMutablePointer<UInt8>] = []
    private var parityPtrsScratch: [UnsafePointer<UInt8>] = []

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
        recoveredShard0 = false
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
        let shard0Missing = !hasData(0)
        guard recoverMissingShards(slab: slab) else { return false }
        recoveredShard0 = shard0Missing
        for idx in 0 ..< dataShards where !hasData(idx) {
            dataLengths[idx] = shardSize
            totalBytes += shardSize
        }
        assembled = true
        return true
    }

    private func recoverMissingShards(slab: FrameSlab) -> Bool {
        presentMaskScratch.removeAll(keepingCapacity: true)
        dataPtrsScratch.removeAll(keepingCapacity: true)
        parityPtrsScratch.removeAll(keepingCapacity: true)
        var missingCount = 0
        for idx in 0 ..< dataShards {
            if hasData(idx) {
                presentMaskScratch.append(1)
            } else {
                presentMaskScratch.append(0)
                missingCount += 1
            }
            dataPtrsScratch.append(slab.pointer.advanced(by: idx * shardSize))
        }
        guard parityRows.count >= missingCount else { return false }
        for off in parityOffsets {
            parityPtrsScratch.append(UnsafePointer<UInt8>(paritySlab.pointer.advanced(by: off)))
        }
        return dataPtrsScratch.withUnsafeBufferPointer { dBuf in
            presentMaskScratch.withUnsafeBufferPointer { mBuf in
                parityPtrsScratch.withUnsafeBufferPointer { pBuf in
                    parityRows.withUnsafeBufferPointer { rBuf in
                        guard let dBase = dBuf.baseAddress,
                              let mBase = mBuf.baseAddress,
                              let pBase = pBuf.baseAddress,
                              let rBase = rBuf.baseAddress else { return false }
                        return dish_rs_rebuild_block_vandermonde(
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

/// Multi-block reassembly state for one Moonlight video frame using a fixed
/// 4-slot pooled `MoonlightVideoBlock` array (zero per-frame heap allocations).
final class MoonlightFrameAssembly {
    static let maxBlocks = 4

    var frameIndex: UInt32 = 0
    var lastBlockIndex = 0
    let blockSlots: [MoonlightVideoBlock] = (0 ..< maxBlocks).map { _ in MoonlightVideoBlock() }
    var blockActive: [Bool] = [false, false, false, false]
    var block0HasFrameHeader = false
    var firstArrivalUs: UInt64 = 0
    var highestSeq: UInt16 = 0
    var packetsReceived = 0
    var dataReceived = 0
    var parityReceived = 0
    var fecPercentage: UInt8 = 0

    func reset(frameIndex: UInt32, lastBlockIndex: Int, arrivalUs: UInt64, pool: FrameSlabPool) {
        recycleAll(pool: pool)
        self.frameIndex = frameIndex
        self.lastBlockIndex = min(Self.maxBlocks - 1, max(0, lastBlockIndex))
        block0HasFrameHeader = false
        firstArrivalUs = arrivalUs
        highestSeq = 0
        packetsReceived = 0
        dataReceived = 0
        parityReceived = 0
        fecPercentage = 0
    }

    func recycleAll(pool: FrameSlabPool) {
        for idx in 0 ..< Self.maxBlocks {
            let block = blockSlots[idx]
            if let slab = block.slab {
                pool.recycle(slab)
                block.slab = nil
            }
            block.assembled = false
            blockActive[idx] = false
        }
    }

    func block(at index: Int) -> MoonlightVideoBlock? {
        guard index >= 0, index < Self.maxBlocks, blockActive[index] else { return nil }
        return blockSlots[index]
    }

    func activateBlock(at index: Int, dataShards: Int, shardSize: Int, slab: FrameSlab) -> MoonlightVideoBlock? {
        guard index >= 0, index < Self.maxBlocks else { return nil }
        let block = blockSlots[index]
        block.reset(dataShards: dataShards, shardSize: shardSize, slab: slab)
        blockActive[index] = true
        return block
    }

    func isComplete() -> Bool {
        for idx in 0 ... lastBlockIndex {
            guard blockActive[idx], blockSlots[idx].assembled else { return false }
        }
        return true
    }

    /// Concatenates assembled blocks contiguously into `target`, stripping the
    /// 8-byte per-frame header on block 0 shard 0 AFTER FEC reassembly.
    func copyInto(_ target: FrameSlab) -> Int {
        var total = 0
        let stripShard0Header = block0HasFrameHeader || (blockActive[0] && blockSlots[0].recoveredShard0)
        for idx in 0 ... lastBlockIndex {
            guard blockActive[idx] else { continue }
            let block = blockSlots[idx]
            guard let slab = block.slab else { continue }
            for shardIdx in 0 ..< block.dataShards {
                let len = block.dataLengths[shardIdx]
                guard len > 0 else { continue }
                let skip = (idx == 0 && shardIdx == 0 && stripShard0Header
                    && len >= MoonlightVideoPacketHeader.frameHeaderBytes)
                    ? MoonlightVideoPacketHeader.frameHeaderBytes
                    : 0
                let copyLen = len - skip
                guard copyLen > 0 else { continue }
                target.reserve(total + copyLen)
                target.pointer.advanced(by: total).update(
                    from: slab.pointer.advanced(by: shardIdx * block.shardSize + skip),
                    count: copyLen
                )
                total += copyLen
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
        let packetSize: Int
        let videoKey: SymmetricKey?

        init(
            address: String,
            port: UInt16,
            pingPayload: String,
            codec: ScreenVideoCodec,
            width: Int,
            height: Int,
            fps: Int,
            initialHdr10: Bool,
            chroma444: Bool,
            packetSize: Int = 1392,
            videoKey: SymmetricKey?
        ) {
            self.address = address
            self.port = port
            self.pingPayload = pingPayload
            self.codec = codec
            self.width = width
            self.height = height
            self.fps = fps
            self.initialHdr10 = initialHdr10
            self.chroma444 = chroma444
            self.packetSize = max(512, packetSize)
            self.videoKey = videoKey
        }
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

    func setHdr10(_ enabled: Bool, metadata: MoonlightHdrMetadata? = nil) {
        hdr10Flag.set(enabled)
        frameMailbox.setHdrMetadata(enabled ? metadata : nil)
    }

    func start() {
        guard !running.getAndSet(true) else { return }
        if !config.initialHdr10 {
            frameMailbox.setHdrMetadata(nil)
        }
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
