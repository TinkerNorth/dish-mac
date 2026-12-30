// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.
//
// Regression unit tests covering P0-1 through P0-7 hot-path, concurrency,
// FEC, audio wraparound, and render-thread fixes.

import DishAtomics
import DishCore
import Foundation
import XCTest
@testable import DishEngine

private final class RecordingPlayInputSink: PlayInputSink, @unchecked Sendable {
    var keyboardEvents: [KeyboardPacket] = []
    var absEvents: [PointerAbsPacket] = []
    var relEvents: [PointerRelPacket] = []
    var buttonEvents: [(down: Bool, button: UInt8, active: PointerButtonMask)] = []
    var scrollEvents: [(v: Int16, h: Int16, active: PointerButtonMask)] = []

    func sendKeyboard(_ packet: KeyboardPacket) {
        keyboardEvents.append(packet)
    }

    func sendText(_: String) {}

    func sendPointerAbs(_ packet: PointerAbsPacket) {
        absEvents.append(packet)
    }

    func sendPointerRel(_ packet: PointerRelPacket) {
        relEvents.append(packet)
    }

    func sendScroll(vertical: Int16, horizontal: Int16, activeButtons: PointerButtonMask) {
        scrollEvents.append((vertical, horizontal, activeButtons))
    }

    func sendMouseButton(down: Bool, button: UInt8, activeButtons: PointerButtonMask) {
        buttonEvents.append((down, button, activeButtons))
    }

    func sendSessionMode(_: ScreenSessionMode) {}
    func sendClipboardText(_: String) {}
}

final class AdversarialAuditRegressionTests: XCTestCase {

    // MARK: - P0-1: VideoToolboxDecoder single-thread ownership under concurrent submit + reset + invalidate

    func testVideoToolboxDecoderConcurrentSubmitResetAndInvalidate() throws {
        let frames = try AnnexBTestEncoder.encodeFrames(codec: .h264, width: 320, height: 180, count: 2)
        let mailbox = ScreenFrameMailbox()
        let completions = DecodeCompletionRing()
        let decoder = VideoToolboxDecoder(codec: .h264, frameMailbox: mailbox, completions: completions, onEventReady: {})

        let group = DispatchGroup()
        group.enter()
        DispatchQueue.global(qos: .userInteractive).async {
            defer { group.leave() }
            for idx in 0 ..< 40 {
                frames[idx % frames.count].withUnsafeBytes { raw in
                    decoder.submitDirect(frameNumber: UInt32(idx + 1), buffer: raw, completeAtUs: UInt64(idx * 1000))
                }
                Thread.sleep(forTimeInterval: 0.0005)
            }
        }
        group.enter()
        DispatchQueue.global(qos: .userInteractive).async {
            defer { group.leave() }
            for _ in 0 ..< 10 {
                decoder.reset()
                Thread.sleep(forTimeInterval: 0.002)
            }
        }
        XCTAssertEqual(group.wait(timeout: .now() + 5.0), .success)

        decoder.reset()
        frames[0].withUnsafeBytes { raw in
            decoder.submitDirect(frameNumber: 999, buffer: raw, completeAtUs: 999_000)
        }
        XCTAssertTrue(
            waitForDecodedFrame(999, in: completions, timeoutSeconds: 5.0),
            "Decoder must recover cleanly after concurrent submit/reset stress"
        )
        decoder.invalidate()
    }

    private func waitForDecodedFrame(_ target: UInt32, in completions: DecodeCompletionRing, timeoutSeconds: Double) -> Bool {
        let deadline = Date().addingTimeInterval(timeoutSeconds)
        while Date() < deadline {
            while let event = completions.pop() {
                if case let .decoded(_, frame, _, _, _, _, _, _, _) = event, frame == target {
                    return true
                }
            }
            RunLoop.current.run(until: Date().addingTimeInterval(0.01))
        }
        return false
    }

    // MARK: - P0-2: Cached PlayInputSink preserves held keys across pointer events

    @MainActor
    func testAppModelCachedPlayInputSinkPreservesHeldKeysAcrossMouseMoves() throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "dish.test.p02.\(UUID().uuidString)"))
        let model = AppContainer(store: ConnectionStore(defaults: defaults, keyStore: InMemoryKeyStore()), defaults: defaults)
        let host = MoonlightHost(name: "Rig", address: "10.0.0.42")
        let conn = MoonlightConnection(id: host.id, host: host)
        model.moonlight.connections[host.id] = conn
        model.screen.mutatePlayWindow {
            $0.connectionId = host.id
            $0.isOpen = true
        }

        model.syncPlayInputSink()
        let firstSink = try XCTUnwrap(model.cachedPlaySink)
        let recording = RecordingPlayInputSink()
        model.cachedPlaySink = recording
        model.playInputRouter.attach(sink: recording, swapCommandControl: false)

        // Press W (macKeyCode 13) then move pointer & click — must reuse sink and NEVER emit releaseAllKeys.
        model.sendPlayKey(macKeyCode: 13, down: true, modifiers: [], isRepeat: false)
        model.sendPlayPointerAbs(x: 1000, y: 2000)
        model.sendPlayPointerRel(dx: 12, dy: -5)
        model.sendPlayMouseButton(button: 1, down: true)
        model.sendPlayMouseButton(button: 1, down: false)

        XCTAssertFalse(firstSink === recording)
        XCTAssertTrue(model.cachedPlaySink === recording, "syncPlayInputSink must reuse cached sink")
        XCTAssertEqual(recording.keyboardEvents.count, 1, "Pointer events must not trigger releaseAllKeys")
        XCTAssertFalse(recording.keyboardEvents[0].flags.contains(.releaseAllKeys))
        XCTAssertEqual(recording.absEvents.count, 1)
        XCTAssertEqual(recording.relEvents.count, 1)
    }

    // MARK: - P0-3: ScreenAudioPlayer deinit safety + ScreenAudioOutputUnit retains ring

    func testScreenAudioPlayerDeinitAndOutputUnitRetainsRing() {
        weak var weakPlayer: ScreenAudioPlayer?
        autoreleasepool {
            let player = ScreenAudioPlayer(channels: 2, outputFactory: { _ in nil })
            weakPlayer = player
            let pkt = ScreenAudioPacket(
                flags: [],
                seq: 1,
                sendTimeUs: 100,
                captureAgeUs: 10,
                primary: Data([0xF8, 0xFF, 0xFE]),
                previous: nil
            )
            player.enqueue(pkt)
        }
        XCTAssertNil(weakPlayer, "ScreenAudioPlayer must deinit cleanly without resurrection")

        weak var weakRing: ScreenAudioRing?
        var heldUnit: ScreenAudioOutputUnit?
        autoreleasepool {
            let ring = ScreenAudioRing(channels: 2)
            weakRing = ring
            heldUnit = ScreenAudioOutputUnit(ring: ring)
        }
        if heldUnit != nil {
            XCTAssertNotNil(weakRing, "ScreenAudioOutputUnit must strongly retain its ScreenAudioRing")
            heldUnit = nil
        }
        XCTAssertNil(weakRing, "ScreenAudioRing must deallocate once output unit is released")
    }

    // MARK: - P0-4: Moonlight RTP 16-bit sequence unwrapper crosses 65535 -> 0

    func testMoonlightRtpSequenceUnwrapperCrossesWraparound() {
        var unwrapper = RtpSequenceUnwrapper()
        XCTAssertEqual(unwrapper.unwrap(65533), 65533)
        XCTAssertEqual(unwrapper.unwrap(65534), 65534)
        XCTAssertEqual(unwrapper.unwrap(65535), 65535)
        XCTAssertEqual(unwrapper.unwrap(0), 65536)
        XCTAssertEqual(unwrapper.unwrap(1), 65537)
        XCTAssertEqual(unwrapper.unwrap(2), 65538)
        // Late out-of-order packet from before wraparound unwraps cleanly to 65535 without retreating head.
        XCTAssertEqual(unwrapper.unwrap(65535), 65535)
        XCTAssertEqual(unwrapper.unwrap(3), 65539)
    }

    // MARK: - P0-5: 1392B out-of-order multi-shard reassembly & Vandermonde RS video + audio recovery

    func testMoonlightMultiShard1392BOutOfOrderAndHeaderStripPostAssembly() {
        let packetSize = 1392
        let shard0 = makePatternShard(length: packetSize, seed: 0x10)
        let shard1 = makePatternShard(length: packetSize, seed: 0x40)
        let shard2 = makePatternShard(length: 412, seed: 0x80)
        let pool = FrameSlabPool(preallocate: 2, maxCount: 4, initialCapacity: 8192)
        let assembly = MoonlightFrameAssembly()
        assembly.reset(frameIndex: 42, lastBlockIndex: 0, arrivalUs: 1000, pool: pool)

        let slab = pool.checkout(minBytes: 3 * packetSize)
        guard let block = assembly.activateBlock(at: 0, dataShards: 3, shardSize: packetSize, slab: slab) else {
            return XCTFail("Failed to activate block 0")
        }
        // Out-of-order arrival: short final shard 2 first, then shard 1, then shard 0 with 8B header.
        XCTAssertTrue(shard2.withUnsafeBytes { block.insert(shardIndex: 2, isParity: false, payload: $0) })
        XCTAssertTrue(shard1.withUnsafeBytes { block.insert(shardIndex: 1, isParity: false, payload: $0) })
        assembly.block0HasFrameHeader = true
        XCTAssertTrue(shard0.withUnsafeBytes { block.insert(shardIndex: 0, isParity: false, payload: $0) })
        XCTAssertTrue(block.tryAssemble())
        XCTAssertTrue(assembly.isComplete())

        let out = FrameSlab(initialCapacity: 8192)
        let total = assembly.copyInto(out)
        let expected = Array(shard0.dropFirst(8)) + shard1 + shard2
        XCTAssertEqual(total, expected.count)
        let actual = Array(UnsafeBufferPointer(start: out.pointer, count: total))
        XCTAssertEqual(actual, expected, "Shards 1..2 must keep all 1392 bytes and shard 0 strips 8B post-assembly")
        assembly.recycleAll(pool: pool)
    }

    func testMoonlightVandermondeFecRecoversLostVideoAndAudioShards() {
        let shardSize = 1392
        let dataCount = 4
        let parityCount = 2
        let shards = (0 ..< dataCount).map { makePatternShard(length: shardSize, seed: UInt8(0x21 + $0 * 19)) }
        let parities = encodeVandermondeParities(shards: shards, parityCount: parityCount, shardSize: shardSize)

        let pool = FrameSlabPool(preallocate: 2, maxCount: 4, initialCapacity: 16384)
        let assembly = MoonlightFrameAssembly()
        assembly.reset(frameIndex: 99, lastBlockIndex: 0, arrivalUs: 2000, pool: pool)
        let slab = pool.checkout(minBytes: dataCount * shardSize)
        guard let block = assembly.activateBlock(at: 0, dataShards: dataCount, shardSize: shardSize, slab: slab) else {
            return XCTFail("Failed to activate block 0")
        }
        // Drop shard 0 and shard 2; deliver data shards 1, 3 and Vandermonde parities 0, 1.
        XCTAssertTrue(shards[1].withUnsafeBytes { block.insert(shardIndex: 1, isParity: false, payload: $0) })
        XCTAssertTrue(shards[3].withUnsafeBytes { block.insert(shardIndex: 3, isParity: false, payload: $0) })
        XCTAssertTrue(parities[0].withUnsafeBytes { block.insert(shardIndex: dataCount, isParity: true, payload: $0) })
        XCTAssertTrue(parities[1].withUnsafeBytes { block.insert(shardIndex: dataCount + 1, isParity: true, payload: $0) })
        XCTAssertTrue(block.tryAssemble())
        XCTAssertTrue(block.recoveredShard0)

        let out = FrameSlab(initialCapacity: 16384)
        let total = assembly.copyInto(out)
        let expected = Array(shards[0].dropFirst(8)) + shards[1] + shards[2] + shards[3]
        XCTAssertEqual(total, expected.count)
        XCTAssertEqual(Array(UnsafeBufferPointer(start: out.pointer, count: total)), expected)
        assembly.recycleAll(pool: pool)

        // Also verify AudioFecBlock RS(6,4) Vandermonde recovery when 2 of 4 Opus shards drop.
        let audioSize = 96
        let audioShards = (0 ..< 4).map { makePatternShard(length: audioSize, seed: UInt8(0x55 + $0 * 7)) }
        let audioParities = encodeVandermondeParities(shards: audioShards, parityCount: 2, shardSize: audioSize)
        let audioFec = AudioFecBlock()
        audioFec.reset(baseSeq: 100)
        audioShards[0].withUnsafeBytes { audioFec.storeData(offset: 0, bytes: $0) }
        audioShards[3].withUnsafeBytes { audioFec.storeData(offset: 3, bytes: $0) }
        audioParities[0].withUnsafeBytes { audioFec.storeParity(shardIndex: 0, bytes: $0) }
        audioParities[1].withUnsafeBytes { audioFec.storeParity(shardIndex: 1, bytes: $0) }
        var recovered: [UInt16: [UInt8]] = [:]
        audioFec.recoverMissing { seq, raw in
            recovered[seq] = Array(raw.bindMemory(to: UInt8.self))
        }
        XCTAssertEqual(recovered[101], audioShards[1])
        XCTAssertEqual(recovered[102], audioShards[2])
    }

    // MARK: - P0-6: ScreenRenderThread coalesced wake & atomic drawable metrics

    func testScreenRenderThreadCoalescesBurstWakesAndMailboxPublishesDrawableMetrics() {
        let mailbox = ScreenFrameMailbox()
        mailbox.updateDrawableMetrics(widthPx: 3840, heightPx: 2160, backingScale: 2.0)
        let metrics = mailbox.desiredDrawableMetrics
        XCTAssertEqual(metrics.widthPx, 3840)
        XCTAssertEqual(metrics.heightPx, 2160)
        XCTAssertEqual(metrics.backingScale, 2.0, accuracy: 0.001)
        XCTAssertTrue(mailbox.consumeRedrawRequest())

        let thread = ScreenRenderThread(refreshHz: 120)
        let ticks = AtomicCounter()
        thread.start(
            setup: { 0 },
            tick: { _ in
                ticks.increment()
                Thread.sleep(forTimeInterval: 0.002)
            },
            teardown: { _ in }
        )
        for _ in 0 ..< 500 {
            thread.wake()
        }
        Thread.sleep(forTimeInterval: 0.02)
        thread.stop()
        XCTAssertGreaterThanOrEqual(ticks.current(), 1)
        XCTAssertLessThan(thread.wakeSignalCount, 50, "500 burst wakes must coalesce instead of spin-storming")
    }

    // MARK: - P0-7: Atomic C11 current_rate concurrent reads & writes

    func testDishAudioRingCurrentRateAtomicConcurrentAccess() {
        let ring = ScreenAudioRing(channels: 2)
        let samples = [Float](repeating: 0.1, count: 480)
        samples.withUnsafeBufferPointer { buf in
            for _ in 0 ..< 20 {
                ring.write(buf)
            }
        }
        let done = AtomicBool(false)
        let outOfRange = AtomicCounter()
        let readerGroup = DispatchGroup()
        readerGroup.enter()
        DispatchQueue.global(qos: .userInteractive).async {
            defer { readerGroup.leave() }
            while !done.get() {
                let rate = ring.currentResampleRate
                if !(0.95 ... 1.05).contains(rate) {
                    outOfRange.increment()
                }
            }
        }
        var dst = [Float](repeating: 0, count: 480)
        for _ in 0 ..< 200 {
            samples.withUnsafeBufferPointer { ring.write($0) }
            dst.withUnsafeMutableBufferPointer { buf in
                if let base = buf.baseAddress {
                    ring.read(into: base, count: 480)
                }
            }
        }
        done.set(true)
        XCTAssertEqual(readerGroup.wait(timeout: .now() + 3.0), .success)
        XCTAssertEqual(outOfRange.current(), 0, "Atomic current_rate must never produce torn reads")
    }

    // MARK: - Helpers

    private func makePatternShard(length: Int, seed: UInt8) -> [UInt8] {
        var bytes = [UInt8](repeating: 0, count: length)
        for idx in 0 ..< length {
            bytes[idx] = UInt8(truncatingIfNeeded: Int(seed) &+ idx &* 37)
        }
        return bytes
    }

    private func encodeVandermondeParities(shards: [[UInt8]], parityCount: Int, shardSize: Int) -> [[UInt8]] {
        var out = (0 ..< parityCount).map { _ in [UInt8](repeating: 0, count: shardSize) }
        var dataCopies: [UnsafeMutablePointer<UInt8>] = []
        var dataPtrs: [UnsafePointer<UInt8>] = []
        for idx in 0 ..< shards.count {
            let copy = UnsafeMutablePointer<UInt8>.allocate(capacity: shardSize)
            shards[idx].withUnsafeBufferPointer { buf in
                if let base = buf.baseAddress {
                    copy.update(from: base, count: shardSize)
                }
            }
            dataCopies.append(copy)
            dataPtrs.append(UnsafePointer(copy))
        }
        defer {
            for ptr in dataCopies {
                ptr.deallocate()
            }
        }
        let parityPtrs: [UnsafeMutablePointer<UInt8>] = (0 ..< parityCount).map { _ in
            UnsafeMutablePointer<UInt8>.allocate(capacity: shardSize)
        }
        defer {
            for ptr in parityPtrs {
                ptr.deallocate()
            }
        }
        let ok = dataPtrs.withUnsafeBufferPointer { dBuf in
            parityPtrs.withUnsafeBufferPointer { pBuf in
                guard let dBase = dBuf.baseAddress, let pBase = pBuf.baseAddress else { return false }
                return dish_rs_encode_parity_vandermonde(
                    UInt32(shards.count),
                    shardSize,
                    dBase,
                    UInt32(parityCount),
                    pBase
                )
            }
        }
        XCTAssertTrue(ok)
        for idx in 0 ..< parityCount {
            out[idx] = Array(UnsafeBufferPointer(start: parityPtrs[idx], count: shardSize))
        }
        return out
    }
}
