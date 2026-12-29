// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishAtomics
import DishCore
import Foundation
import XCTest
@testable import DishEngine

final class LatencyMultiProtocolAndWolTests: XCTestCase {

    func testSimdGf256ReedSolomonRecoversTwoMissingShards() {
        let blockSize = 4
        let shardSize = 1024
        var originals: [[UInt8]] = []
        for idx in 0 ..< blockSize {
            var shard = [UInt8](repeating: 0, count: shardSize)
            let strideVal = idx + 3
            let offsetVal = idx * 17
            for byteIdx in 0 ..< shardSize {
                let raw = (byteIdx &* strideVal) &+ offsetVal
                shard[byteIdx] = UInt8(truncatingIfNeeded: raw)
            }
            originals.append(shard)
        }
        let (parity0, parity1) = Self.buildTestParity(originals: originals, shardSize: shardSize)
        var w0 = originals[0]
        var w1 = [UInt8](repeating: 0, count: shardSize)
        var w2 = originals[2]
        var w3 = [UInt8](repeating: 0, count: shardSize)
        let presentMask: [UInt8] = [1, 0, 1, 0]
        let rows: [UInt32] = [0, 1]

        let ok = Self.runRsRebuild(
            w0: &w0,
            w1: &w1,
            w2: &w2,
            w3: &w3,
            parity0: parity0,
            parity1: parity1,
            presentMask: presentMask,
            rows: rows
        )
        XCTAssertTrue(ok)
        XCTAssertEqual(w1, originals[1])
        XCTAssertEqual(w3, originals[3])
    }

    private static func gfMul(_ lhs: UInt8, _ rhs: UInt8) -> UInt8 {
        var cur = lhs
        var rem = rhs
        var out: UInt8 = 0
        for _ in 0 ..< 8 {
            if (rem & 1) != 0 {
                out ^= cur
            }
            let high = cur & 0x80
            cur <<= 1
            if high != 0 {
                cur ^= 0x1D
            }
            rem >>= 1
        }
        return out
    }

    private static func buildTestParity(originals: [[UInt8]], shardSize: Int) -> ([UInt8], [UInt8]) {
        var parity0 = [UInt8](repeating: 0, count: shardSize)
        var parity1 = [UInt8](repeating: 0, count: shardSize)
        // Exact Cauchy matrix matching DishCore.FecCodec & DishAtomics.c `dish_cauchy_coeff`:
        // coeff(row, pos) = inv((255 - row) ^ pos) in GF(2^8) 0x11D.
        func gfInv(_ value: UInt8) -> UInt8 {
            for candidate in UInt8(1) ... UInt8(255) where gfMul(value, candidate) == 1 {
                return candidate
            }
            return 0
        }
        for shardIdx in 0 ..< originals.count {
            let c0 = gfInv(UInt8((255 - 0) ^ shardIdx))
            let c1 = gfInv(UInt8((255 - 1) ^ shardIdx))
            for byteIdx in 0 ..< shardSize {
                parity0[byteIdx] ^= gfMul(c0, originals[shardIdx][byteIdx])
                parity1[byteIdx] ^= gfMul(c1, originals[shardIdx][byteIdx])
            }
        }
        return (parity0, parity1)
    }

    private static func runRsRebuild(
        w0: inout [UInt8],
        w1: inout [UInt8],
        w2: inout [UInt8],
        w3: inout [UInt8],
        parity0: [UInt8],
        parity1: [UInt8],
        presentMask: [UInt8],
        rows: [UInt32]
    ) -> Bool {
        let shardSize = w0.count
        return w0.withUnsafeMutableBufferPointer { s0 in
            w1.withUnsafeMutableBufferPointer { s1 in
                w2.withUnsafeMutableBufferPointer { s2 in
                    w3.withUnsafeMutableBufferPointer { s3 in
                        parity0.withUnsafeBufferPointer { p0 in
                            parity1.withUnsafeBufferPointer { p1 in
                                guard let b0 = s0.baseAddress, let b1 = s1.baseAddress,
                                      let b2 = s2.baseAddress, let b3 = s3.baseAddress,
                                      let q0 = p0.baseAddress, let q1 = p1.baseAddress else { return false }
                                let dataPtrs: [UnsafeMutablePointer<UInt8>] = [b0, b1, b2, b3]
                                let parPtrs: [UnsafePointer<UInt8>] = [q0, q1]
                                return dataPtrs.withUnsafeBufferPointer { dBuf in
                                    parPtrs.withUnsafeBufferPointer { pBuf in
                                        presentMask.withUnsafeBufferPointer { mBuf in
                                            rows.withUnsafeBufferPointer { rBuf in
                                                guard let dBase = dBuf.baseAddress,
                                                      let pBase = pBuf.baseAddress,
                                                      let mBase = mBuf.baseAddress,
                                                      let rBase = rBuf.baseAddress else { return false }
                                                return dish_rs_rebuild_block(
                                                    4, shardSize, dBase, mBase, 2, pBase, rBase
                                                )
                                            }
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    func testScreenAudioRingSupportsMultichannelAndDriftResampling() {
        for channels in [2, 6, 8] {
            let ring = ScreenAudioRing(channels: channels)
            let frames = 240
            var input = [Float](repeating: 0, count: frames * channels)
            for frameIdx in 0 ..< frames {
                for ch in 0 ..< channels {
                    input[frameIdx * channels + ch] = Float(ch + 1) * 0.1
                }
            }
            for _ in 0 ..< 4 {
                ring.write(input)
            }
            XCTAssertGreaterThanOrEqual(ring.queuedSamples, frames * channels * 3)
            var out = [Float](repeating: 0, count: frames * channels)
            out.withUnsafeMutableBufferPointer { buf in
                if let base = buf.baseAddress {
                    ring.read(into: base, count: frames * channels)
                }
            }
            XCTAssertEqual(out[0], 0.1, accuracy: 0.02)
            XCTAssertEqual(out[channels - 1], Float(channels) * 0.1, accuracy: 0.02)
        }
    }

    func testWakeOnLanBuildsExact102ByteMagicPacket() throws {
        XCTAssertEqual(normalizeMacAddress("aa-bb-cc-dd-ee-ff"), "AA:BB:CC:DD:EE:FF")
        XCTAssertNil(normalizeMacAddress("not-a-mac"))
        XCTAssertNil(WakeOnLan.parseMacBytes("hello:AA:BB:CC:DD:EE:FF!"))
        XCTAssertNil(WakeOnLan.parseMacBytes("00:00:00:00:00:00"))
        XCTAssertNil(WakeOnLan.parseMacBytes("FF:FF:FF:FF:FF:FF"))
        XCTAssertEqual(WakeOnLan.directedBroadcastIpv4(for: "192.168.1.42"), "192.168.1.255")
        XCTAssertNil(WakeOnLan.directedBroadcastIpv4(for: "999.1.1.1"))
        let packet = try XCTUnwrap(WakeOnLan.buildMagicPacket(macAddress: "AA:BB:CC:DD:EE:FF"))
        XCTAssertEqual(packet.count, 102)
        XCTAssertEqual(Array(packet.prefix(6)), [0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF])
        for rep in 0 ..< 16 {
            let start = 6 + rep * 6
            XCTAssertEqual(Array(packet[start ..< start + 6]), [0xAA, 0xBB, 0xCC, 0xDD, 0xEE, 0xFF])
        }
    }

    func testLanHostClassifierAndFullEightBytePngMagic() {
        XCTAssertTrue(CustomConnectionAutoProbePolicy.isLikelyLanHost("100.64.0.1"))
        XCTAssertTrue(CustomConnectionAutoProbePolicy.isLikelyLanHost("100.127.255.254"))
        XCTAssertFalse(CustomConnectionAutoProbePolicy.isLikelyLanHost("100.128.0.1"))
        XCTAssertFalse(CustomConnectionAutoProbePolicy.isLikelyLanHost("10.evil.com"))
        XCTAssertFalse(CustomConnectionAutoProbePolicy.isLikelyLanHost("192.168.evil.org"))
        XCTAssertTrue(CustomConnectionAutoProbePolicy.isLikelyLanHost("fd00::1"))
        XCTAssertFalse(CustomConnectionAutoProbePolicy.isLikelyLanHost("2001:4860:4860::8888"))
        XCTAssertFalse(AppArtValidation.hasRecognizedImageMagic(Data([0x89, 0x50, 0x4E, 0x47])))
        XCTAssertFalse(AppArtValidation.hasRecognizedImageMagic(Data([0x89, 0x50, 0x4E, 0x47, 0x00, 0x00, 0x00, 0x00])))
        XCTAssertTrue(AppArtValidation.hasRecognizedImageMagic(Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])))
    }

    func testHoldStartChordAndDesktopVirtualMouseAndClipboardAssembler() {
        var chord = HoldStartModeChord()
        XCTAssertFalse(chord.update(startPressed: true, nowMs: 1000))
        XCTAssertFalse(chord.update(startPressed: true, nowMs: 1799))
        XCTAssertTrue(chord.update(startPressed: true, nowMs: 1800))
        XCTAssertFalse(chord.update(startPressed: true, nowMs: 2500), "must fire only once per hold")
        XCTAssertFalse(chord.update(startPressed: false, nowMs: 2600))
        XCTAssertFalse(chord.update(startPressed: true, nowMs: 3000))
        XCTAssertTrue(chord.update(startPressed: true, nowMs: 3800), "must re-arm after release")

        let mapped = PlayPointerGeometry.mapToVideoNormalized(
            pointX: 640, pointY: 360, viewWidth: 1280, viewHeight: 720, videoWidth: 1920, videoHeight: 1080
        )
        XCTAssertEqual(mapped?.x, 32768)
        XCTAssertEqual(mapped?.y, 32768)

        let vm = PlayPointerGeometry.virtualMouseStep(rightStickX: 32767, rightStickY: -32767, leftStickX: 0, leftStickY: 32767)
        XCTAssertGreaterThan(vm.dx, 0)
        XCTAssertGreaterThan(vm.dy, 0)
        XCTAssertGreaterThan(vm.scrollV, 0)

        var assembler = ClipboardChunkAssembler()
        let encoded = Protocol7Wire.encodeClipboardChunks(transferId: 5, text: "Hello from remote PC")
        var result: String?
        for raw in encoded {
            if let pkt = Protocol7Wire.parseClipboardChunk(raw) {
                result = assembler.ingest(pkt)
            }
        }
        XCTAssertEqual(result, "Hello from remote PC")
    }

    @MainActor
    func testConnectionHubDeduplicatesSameLanPcIntoOneCard() {
        let sat = ConnectionSummary(
            id: "mid:pc-1",
            name: "Den PC",
            address: "192.168.1.20",
            udpPort: 9876,
            live: .connected,
            boundSlotId: nil,
            kind: .satellite,
            availableProtocols: [.satellite],
            macAddress: "AA:BB:CC:DD:EE:FF"
        )
        let apollo = ConnectionSummary(
            id: "moonlight:apollo-1",
            name: "Den PC",
            address: "192.168.1.20",
            live: .ready,
            boundSlotId: nil,
            kind: .moonlight,
            availableProtocols: [.moonlight],
            vendor: .apollo,
            macAddress: "AA:BB:CC:DD:EE:FF"
        )
        let merged = ConnectionHub.deduplicateSummaries([sat, apollo])
        XCTAssertEqual(merged.count, 1)
        XCTAssertEqual(merged[0].id, "mid:pc-1")
        XCTAssertEqual(Set(merged[0].availableProtocols), Set([.satellite, .moonlight]))
    }

    @MainActor
    func testMoonlightDisconnectMemoryPreventsUnrequestedAutoReconnect() throws {
        let suite = "dish.test.moonlight.disconnect.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = MoonlightHostStore(defaults: defaults)
        let host = MoonlightHost(name: "Den PC", address: "10.0.0.5", uniqueId: "test-1")
        store.put(RememberedMoonlightHost(host: host, paired: true))
        let manager = MoonlightConnectionManager(
            store: store,
            gateway: MoonlightGateway(identity: nil, pins: ConnectionStore(defaults: defaults).pinVault),
            identity: nil
        )

        // Explicit disconnect records user-disconnect memory
        manager.disconnect(hostId: host.id)
        XCTAssertTrue(manager.userDisconnectedHostIds.contains(host.id))

        // Sleep teardown does NOT add to userDisconnectedHostIds
        let host2 = MoonlightHost(name: "Loft PC", address: "10.0.0.6", uniqueId: "test-2")
        store.put(RememberedMoonlightHost(host: host2, paired: true))
        manager.stopSessionsForSleep()
        XCTAssertFalse(manager.userDisconnectedHostIds.contains(host2.id))

        // Explicit reconnect clears user-disconnect memory
        manager.reconnectHost(host.id)
        XCTAssertFalse(manager.userDisconnectedHostIds.contains(host.id))
    }
}
