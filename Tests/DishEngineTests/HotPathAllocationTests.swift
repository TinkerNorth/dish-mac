// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import CryptoKit
import Darwin
import Foundation
import XCTest
@testable import DishCore
@testable import DishEngine

/// Verifies that macOS steady-state real-time hot paths perform zero heap
/// allocations on their executing thread using Darwin's `malloc_logger` hook.
final class HotPathAllocationTests: XCTestCase {

    func testMallocProbeDetectsHeapAllocation() {
        var holder: UnsafeMutableRawPointer?
        let allocs = MallocProbe.measureAllocations {
            holder = malloc(256)
            if let ptr = holder {
                free(ptr)
            }
        }
        XCTAssertGreaterThan(allocs, 0, "MallocProbe must observe real Darwin heap allocations (cannot silently return 0)")
    }

    func testPadFeedPublishIsZeroAllocation() {
        let sink = CountingInputSink()
        let feed = PadFeed(deviceId: "alloc-pad", lastInputMs: AtomicInt(), sent: AtomicCounter())
        feed.post(route: Route(sink: sink, flags: ForwardingFlags()))
        var report = GamepadReport()
        report.buttons = 1
        feed.publishIfChanged(report)

        let allocs = MallocProbe.measureAllocations {
            var tick: UInt16 = 2
            while tick < 502 {
                report.buttons = tick
                feed.publishIfChanged(report)
                tick += 1
            }
        }
        XCTAssertEqual(sink.count.current(), 501)
        XCTAssertEqual(allocs, 0, "PadFeed.publishIfChanged must allocate 0 heap objects in steady state")
    }

    func testPadFeedPublishWithActivePlayChordIsZeroAllocation() {
        let sink = CountingInputSink()
        let feed = PadFeed(deviceId: "alloc-chord-pad", lastInputMs: AtomicInt(), sent: AtomicCounter())
        feed.post(route: Route(sink: sink, flags: ForwardingFlags()))
        feed.setPlayChordMode(active: true, desktopMode: false, wakeRelay: nil)
        var report = GamepadReport()
        report.buttons = 1
        feed.publishIfChanged(report)

        let allocs = MallocProbe.measureAllocations {
            var tick: UInt16 = 2
            while tick < 502 {
                report.buttons = tick
                feed.publishIfChanged(report)
                tick += 1
            }
        }
        XCTAssertEqual(allocs, 0, "PadFeed.publishIfChanged with active Play chord filter must allocate 0 heap objects")
    }

    func testAudioRingsAreZeroAllocation() {
        let windowRing = WindowRing(channels: 2, capacityWindows: 8)
        let micRing = MicSampleRing(windowSamples: AudioWire.samplesPerChannel, capacityWindows: 8)
        let screenRing = ScreenAudioRing(capacityWindows: 16)

        let stereoIn = [Float](repeating: 0.25, count: AudioWire.samplesPerChannel * 2)
        var stereoOut = [Float](repeating: 0, count: AudioWire.samplesPerChannel * 2)
        let monoIn = [Float](repeating: 0.5, count: AudioWire.samplesPerChannel)
        var monoOut = [Float](repeating: 0, count: AudioWire.samplesPerChannel)
        let screenIn = [Float](repeating: 0.1, count: ScreenAudioRing.windowSamples)
        var screenOut = [Float](repeating: 0, count: ScreenAudioRing.windowSamples)

        var allocs: Int64 = -1
        stereoIn.withUnsafeBufferPointer { sIn in
            stereoOut.withUnsafeMutableBufferPointer { sOut in
                monoIn.withUnsafeBufferPointer { mIn in
                    screenIn.withUnsafeBufferPointer { scIn in
                        screenOut.withUnsafeMutableBufferPointer { scOut in
                            guard let sOutBase = sOut.baseAddress,
                                  let mInBase = mIn.baseAddress,
                                  let scOutBase = scOut.baseAddress else { return }
                            allocs = MallocProbe.measureAllocations {
                                var iteration = 0
                                while iteration < 200 {
                                    windowRing.write(sIn)
                                    windowRing.readInterleaved(
                                        into: sOutBase,
                                        frames: AudioWire.samplesPerChannel,
                                        destChannels: 2,
                                        channelOffset: 0
                                    )
                                    _ = micRing.push(mInBase, frames: AudioWire.samplesPerChannel)
                                    _ = micRing.popWindow(into: &monoOut)
                                    screenRing.write(scIn)
                                    screenRing.read(into: scOutBase, count: ScreenAudioRing.windowSamples)
                                    iteration += 1
                                }
                            }
                        }
                    }
                }
            }
        }
        XCTAssertEqual(allocs, 0, "WindowRing, MicSampleRing, and ScreenAudioRing must perform 0 heap allocations")
    }

    func testPacketSendAndHidRingsAreZeroAllocation() {
        let laneRing = LanePacketRing()
        let screenPacketRing = ScreenAudioPacketRing()
        let hidRing = HidReportRing()
        let sendCounter = AtomicWord.allocate(0)
        defer { sendCounter.deallocate() }
        let stubSeals = AtomicCounter()
        let stubSends = AtomicCounter()
        let sender = HotPathAllocationSupport.makeStubSealedSender(sendCounter: sendCounter, seals: stubSeals, sends: stubSends)
        defer { _ = sender.close() }
        let session = sender.currentSession

        let opusBytes = Data([0x11, 0x22, 0x33, 0x44])
        let audioFrame = AudioFrame(controllerIndex: 0, seq: 1, opus: opusBytes)
        let screenAudio = ScreenAudioPacket(flags: [], seq: 1, sendTimeUs: 1000, captureAgeUs: 500, primary: opusBytes, previous: nil)
        var hidBytes: [UInt8] = [0x01, 0x02, 0x03, 0x04]

        var allocs: Int64 = -1
        hidBytes.withUnsafeMutableBufferPointer { hidMut in
            let hidBuf = UnsafeBufferPointer(hidMut)
            let hidBase = hidMut.baseAddress
            let step: (Int) -> Void = { iter in
                _ = laneRing.push(.speaker, audioFrame)
                _ = laneRing.pop()
                _ = screenPacketRing.push(screenAudio)
                _ = screenPacketRing.popInPlace { _, _, _ in }
                hidBase?[0] = UInt8(truncatingIfNeeded: iter)
                hidRing.write(hidBuf, uptimeNs: UInt64(iter))
                _ = sender.send(session: session, msgType: ProtocolConstants.msgInput, payloadCount: 8) { out in
                    out[0] = UInt8(truncatingIfNeeded: iter)
                }
            }
            step(0)
            allocs = MallocProbe.measureAllocations {
                var iter = 1
                while iter <= 100 {
                    step(iter)
                    iter += 1
                }
            }
        }
        XCTAssertEqual(stubSeals.current(), 101, "stub seal must execute directly on the calling thread")
        XCTAssertEqual(stubSends.current(), 101, "stub sendto must execute directly on the calling thread")
        XCTAssertEqual(
            allocs,
            0,
            "Ruling 9A Law 1: TurnQueue.leave + takeTurn with a stub seal (and audio/HID rings) must allocate 0 heap objects"
        )
    }

    func testSatelliteSendEncryptedAddsZeroAllocationsOverCryptoKitSeal() {
        let sends = AtomicCounter()
        let client = SatelliteClient(sendDatagram: { _, _, count, _, _, _ in
            sends.increment()
            return count
        })
        let key = SymmetricKey(data: Data(repeating: 0x33, count: 32))
        let token: UInt32 = 7
        XCTAssertTrue(client.setConnectionParams(host: "127.0.0.1", udpPort: 9, token: token, sessionKey: key))
        defer { client.closeSocket() }

        let payloadCount = ProtocolConstants.inputPayloadBytesV4
        let plainBytes = [UInt8](repeating: 0x5A, count: ProtocolConstants.innerHeaderSize + payloadCount)
        var rawCryptoKitAllocs: Int64 = -1
        var sendAllocs: Int64 = -1

        plainBytes.withUnsafeBytes { rawPlain in
            _ = HotPathAllocationSupport.measureRawChaChaSealAllocations(plaintext: rawPlain, key: key, token: token, iterations: 1)
            client.sendEncrypted(msgType: ProtocolConstants.msgInput, payloadCount: payloadCount) { out in
                out[0] = 0
            }
            rawCryptoKitAllocs = HotPathAllocationSupport.measureRawChaChaSealAllocations(
                plaintext: rawPlain,
                key: key,
                token: token,
                iterations: 10
            )
            sendAllocs = MallocProbe.measureAllocations {
                var iter: UInt8 = 1
                while iter <= 10 {
                    client.sendEncrypted(msgType: ProtocolConstants.msgInput, payloadCount: payloadCount) { out in
                        out[0] = iter
                    }
                    iter += 1
                }
            }
        }
        XCTAssertEqual(sends.current(), 11, "sendEncrypted must seal and send directly on the calling thread")
        XCTAssertGreaterThan(rawCryptoKitAllocs, 0, "Raw CryptoKit baseline must measure real CryptoKit ChaChaPoly.seal allocations")
        XCTAssertLessThanOrEqual(
            sendAllocs,
            rawCryptoKitAllocs,
            "Ruling 9A Law 2: SatelliteClient.sendEncrypted must add 0 Dish allocations over raw CryptoKit ChaChaPoly.seal"
        )
    }

    func testScreenWireDecodeAndReplayAreZeroAllocation() throws {
        let fixtures = try HotPathAllocationSupport.makeScreenFixtures()
        var replay = ReplayWindow()
        var store = FrameStore(maxFrameBytes: 65536)
        try HotPathAllocationSupport.warmScreenHotPath(fixtures: fixtures, replay: &replay, store: &store)

        let decodeVideoAllocs = MallocProbe.measureAllocations {
            var iter = 0
            while iter < 100 {
                _ = ScreenWire.decodeVideo(fixtures.videoInner)
                iter += 1
            }
        }
        let decodeAudioAllocs = MallocProbe.measureAllocations {
            var iter = 0
            while iter < 100 {
                _ = ScreenWire.decodeAudio(fixtures.audioInner)
                iter += 1
            }
        }
        var parseReplayAllocs: Int64 = -1
        fixtures.sealed.withUnsafeBytes { (rawSealed: UnsafeRawBufferPointer) in
            parseReplayAllocs = MallocProbe.measureAllocations {
                var iter = 0
                while iter < 100 {
                    if let header = MediaCrypto.parseHeader(rawSealed) {
                        let pktNum = header.packetNumber &+ UInt64(iter) &+ 1
                        if replay.shouldAccept(pktNum) {
                            replay.commit(pktNum, nowUs: UInt64(iter) &* 1000 &+ 2000)
                        }
                    }
                    iter += 1
                }
            }
        }
        XCTAssertEqual(decodeVideoAllocs, 0, "Zero-copy ScreenWire.decodeVideo must allocate 0 heap objects")
        XCTAssertEqual(decodeAudioAllocs, 0, "Zero-copy ScreenWire.decodeAudio must allocate 0 heap objects")
        XCTAssertEqual(parseReplayAllocs, 0, "MediaCrypto.parseHeader and in-order ReplayWindow must allocate 0 heap objects")
    }

    func testFrameStoreShardIngestAndMediaCryptoBudget() throws {
        let fixtures = try HotPathAllocationSupport.makeScreenFixtures()
        var replay = ReplayWindow()
        var store = FrameStore(maxFrameBytes: 65536)
        try HotPathAllocationSupport.warmScreenHotPath(fixtures: fixtures, replay: &replay, store: &store)

        let shardAllocs = MallocProbe.measureAllocations {
            _ = store.ingestVideo(fixtures.shard1, arrivalUs: 1010)
            _ = store.ingestVideo(fixtures.shard2, arrivalUs: 1020)
        }
        var openAllocs: Int64 = -1
        var rawCryptoKitAllocs: Int64 = -1
        fixtures.sealed.withUnsafeBytes { (rawSealed: UnsafeRawBufferPointer) in
            rawCryptoKitAllocs = HotPathAllocationSupport.measureRawChaChaOpenAllocations(rawSealed: rawSealed, key: fixtures.key)
            openAllocs = MallocProbe.measureAllocations {
                _ = try? MediaCrypto.openDatagram(
                    rawSealed,
                    aead: .chacha20poly1305,
                    key: fixtures.key,
                    expectedStreamId: 0x1122_3344
                )
            }
        }
        XCTAssertEqual(shardAllocs, 0, "Steady-state FrameStore.ingestVideo into an active PartialVideoFrame must allocate 0 heap objects")
        XCTAssertGreaterThan(rawCryptoKitAllocs, 0, "Raw CryptoKit baseline must measure real CryptoKit allocations")
        XCTAssertLessThanOrEqual(
            openAllocs,
            rawCryptoKitAllocs,
            "MediaCrypto.openDatagram must add 0 wrapper allocations over raw CryptoKit ChaChaPoly.open"
        )
    }

    func testInOrderAudioJitterWindowAndShardPlanAreZeroAllocation() {
        var jitter = AudioJitterWindow()
        let packet = Data([0xAA, 0xBB, 0xCC, 0xDD])
        var emitted = 0
        jitter.push(AudioFrame(controllerIndex: 0, seq: 0, opus: packet)) { _ in emitted += 1 }

        let allocs = MallocProbe.measureAllocations {
            var seq: UInt16 = 1
            while seq < 501 {
                jitter.push(AudioFrame(controllerIndex: 0, seq: seq, opus: packet)) { _ in
                    emitted += 1
                }
                if let plan = ShardPlan(frameBytes: 32000, dataShards: 28) {
                    var sum = 0
                    var block = 0
                    while block < plan.blocks {
                        sum &+= plan.blockDataCount(for: block)
                        block += 1
                    }
                    if sum == 0 {
                        emitted -= 1
                    }
                }
                seq += 1
            }
        }
        XCTAssertEqual(emitted, 501)
        XCTAssertEqual(allocs, 0, "In-order AudioJitterWindow.push and ShardPlan.init must allocate 0 heap objects")
    }

    func testTrackedLockConcurrentStressIsSafe() {
        let lock = TrackedLock("test.stress")
        let counter = AtomicInt(0)
        let group = DispatchGroup()
        for _ in 0 ..< 8 {
            group.enter()
            DispatchQueue.global(qos: .userInteractive).async {
                for _ in 0 ..< 5000 {
                    lock.withLock {
                        _ = counter.incrementAndGet()
                    }
                }
                group.leave()
            }
        }
        XCTAssertEqual(group.wait(timeout: .now() + 10), .success)
        XCTAssertEqual(counter.get(), 40000)
    }
}

extension HotPathAllocationTests {

    /// Ruling 9A Moonlight Law 1: `TurnQueue.leave` + `takeTurn` + `EnetClient`
    /// with stub encrypt/send must perform strictly 0 heap allocations.
    func testMoonlightDirectSendWithStubCipherAndTransportIsZeroAllocation() {
        let stubSeals = AtomicCounter()
        let transport = ZeroAllocControlTransport()
        let session = HotPathAllocationSupport.makeStubMoonlightSession(seals: stubSeals, transport: transport)
        defer { session.stop(sendTermination: false) }
        XCTAssertTrue(HotPathAllocationSupport.connectMoonlightSync(session: session, transport: transport))

        let touch = MoonlightTouchEmission(event: MoonlightTouchEvent.move, pointerId: 1, x: 0.5, y: 0.5, pressure: 1)
        session.sendControllerState(MoonlightInput.PadFrame(controller: 0, activeMask: 1, rightX: 1))
        session.sendControllerMotion(controller: 0, type: MoonlightMotionType.gyro, x: 1, y: 2, z: 3)
        session.sendControllerTouch(controller: 0, emission: touch)

        // 60 x 3 = 180 direct sends (+3 warmup = 183 < 256 slab capacity -> 0 fallbacks).
        let allocs = MallocProbe.measureAllocations {
            var iter: Int16 = 2
            while iter < 62 {
                session.sendControllerState(MoonlightInput.PadFrame(controller: 0, activeMask: 1, rightX: iter))
                session.sendControllerMotion(controller: 0, type: MoonlightMotionType.gyro, x: 1, y: 2, z: 3)
                session.sendControllerTouch(controller: 0, emission: touch)
                iter += 1
            }
        }
        XCTAssertEqual(stubSeals.current(), 183, "stub seal must run directly on the calling thread")
        XCTAssertEqual(transport.rawSends.current(), 183, "stub send must flush directly on the calling thread")
        XCTAssertEqual(session.reliableSlabFallbackCount, 0, "EnetReliableSlab must stay zero-fallback in steady state")
        XCTAssertEqual(
            allocs,
            0,
            "Ruling 9A Moonlight Law 1: TurnQueue.leave + takeTurn + EnetClient with stub encrypt/send must allocate 0 heap objects"
        )
    }

    /// Ruling 9A Moonlight Law 2: full encrypted direct Moonlight ENet send must
    /// add 0 Dish allocations over raw CryptoKit `AES.GCM.seal`.
    func testMoonlightDirectSendAddsZeroAllocationsOverCryptoKitAesGcmSeal() {
        let rikey = Data((0 ..< 16).map { UInt8($0 * 7 + 3) })
        let key = SymmetricKey(data: rikey)
        let transport = ZeroAllocControlTransport()
        let session = MoonlightControlSession(
            rikey: rikey,
            connectData: 0xFE88_1C39,
            transport: transport,
            now: { 100_000 },
            random: { 7 },
            onEvent: { _ in },
            onClosed: {},
            hooks: MoonlightControlHooks(terminationAckTimeoutMs: 0)
        )
        defer { session.stop(sendTermination: false) }
        XCTAssertTrue(HotPathAllocationSupport.connectMoonlightSync(session: session, transport: transport))

        let plainBytes = [UInt8](repeating: 0x5A, count: MoonlightProtocol.controllerMultiLength)
        var rawAesGcmAllocs: Int64 = -1
        var sendAllocs: Int64 = -1
        plainBytes.withUnsafeBytes { rawPlain in
            _ = HotPathAllocationSupport.measureRawAesGcmSealAllocations(plaintext: rawPlain, key: key, iterations: 1)
            session.sendControllerState(MoonlightInput.PadFrame(controller: 0, activeMask: 1, rightX: 1))
            rawAesGcmAllocs = HotPathAllocationSupport.measureRawAesGcmSealAllocations(plaintext: rawPlain, key: key, iterations: 10)
            sendAllocs = MallocProbe.measureAllocations {
                var iter: Int16 = 2
                while iter < 12 {
                    session.sendControllerState(MoonlightInput.PadFrame(controller: 0, activeMask: 1, rightX: iter))
                    iter += 1
                }
            }
        }
        XCTAssertEqual(transport.rawSends.current(), 11, "direct Moonlight ENet send must flush on calling thread")
        XCTAssertEqual(session.reliableSlabFallbackCount, 0)
        XCTAssertGreaterThan(rawAesGcmAllocs, 0, "Raw CryptoKit baseline must observe real AES.GCM.seal allocations")
        XCTAssertLessThanOrEqual(
            sendAllocs,
            rawAesGcmAllocs,
            "Ruling 9A Moonlight Law 2: direct Moonlight send must add 0 Dish allocations over raw CryptoKit AES.GCM.seal"
        )
    }
}
