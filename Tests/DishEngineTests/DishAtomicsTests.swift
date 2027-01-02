// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Darwin
import DishAtomics
import Foundation
import XCTest

/// Direct C-layer unit tests for `Sources/DishAtomics/DishAtomics.c` covering
/// padded atomics, SIMD GF(2^8) kernels, Cauchy & Vandermonde Reed-Solomon
/// rebuilds, the lock-free multichannel `DishAudioRing` + PI resampler, RT
/// thread policy, socket QoS, and loopback UDP batch send/receive.
final class DishAtomicsTests: XCTestCase {

    func testPaddedAtomicsAndSecureZero() {
        let word = dish_atomic_alloc_padded(42)
        defer { dish_atomic_free_padded(word) }
        XCTAssertEqual(dish_atomic_load(word), 42)
        XCTAssertEqual(dish_atomic_load_relaxed(word), 42)
        XCTAssertEqual(dish_atomic_load_seq_cst(word), 42)
        dish_atomic_store(word, 7)
        XCTAssertEqual(dish_atomic_fetch_add(word, 3), 7)
        XCTAssertEqual(dish_atomic_fetch_add_relaxed(word, 5), 10)
        XCTAssertEqual(dish_atomic_exchange(word, 99), 15)
        XCTAssertFalse(dish_atomic_compare_exchange(word, 1, 2))
        XCTAssertTrue(dish_atomic_compare_exchange(word, 99, 100))
        XCTAssertFalse(dish_atomic_compare_exchange_seq_cst(word, 0, 1))
        XCTAssertTrue(dish_atomic_compare_exchange_seq_cst(word, 100, 101))
        dish_atomic_store_relaxed(word, 12)
        dish_atomic_store_seq_cst(word, 13)
        dish_atomic_fence_acquire()
        dish_atomic_fence_release()
        dish_atomic_fence_seq_cst()

        var secret: [UInt8] = [1, 2, 3, 4, 5, 6, 7, 8]
        secret.withUnsafeMutableBytes { buf in
            guard let base = buf.baseAddress else { return }
            dish_secure_zero(base, buf.count)
        }
        XCTAssertEqual(secret, [UInt8](repeating: 0, count: 8))
    }

    func testGf256KernelsAcrossZeroScalarSimd16AndSimd32Sizes() {
        XCTAssertEqual(dish_gf256_mul(0, 7), 0)
        XCTAssertEqual(dish_gf256_mul(7, 0), 0)
        XCTAssertEqual(dish_gf256_inv(0), 0)
        for val: UInt8 in 1 ... 255 {
            XCTAssertEqual(dish_gf256_mul(val, dish_gf256_inv(val)), 1)
        }
        for len in [0, 7, 16, 25, 32, 65] {
            let src = (0 ..< len).map { UInt8(($0 * 13 + 5) & 0xFF) }
            var dst = [UInt8](repeating: 0x5A, count: len)
            dst.withUnsafeMutableBufferPointer { dBuf in
                src.withUnsafeBufferPointer { sBuf in
                    guard let dPtr = dBuf.baseAddress, let sPtr = sBuf.baseAddress else { return }
                    dish_gf256_muladd(dPtr, sPtr, 0, 0x37)
                    dish_gf256_muladd(dPtr, sPtr, len, 0)
                    dish_gf256_muladd(dPtr, sPtr, len, 1)
                    dish_gf256_xor(dPtr, sPtr, len)
                    dish_gf256_muladd(dPtr, sPtr, len, 0x37)
                    dish_gf256_scale(dPtr, 0, 0x19)
                    dish_gf256_scale(dPtr, len, 1)
                    dish_gf256_scale(dPtr, len, 0x19)
                    dish_gf256_scale(dPtr, len, 0)
                }
            }
            XCTAssertEqual(dst, [UInt8](repeating: 0, count: len))
        }
    }

    func testVandermondeReedSolomonEncodeRebuildAndGuards() {
        let blockSize: UInt32 = 4, parityCount: UInt32 = 2, shardSize = 48
        var dataBufs = sampleShards(count: Int(blockSize), size: shardSize)
        let originals = dataBufs
        var parityBufs = (0 ..< Int(parityCount)).map { _ in [UInt8](repeating: 0, count: shardSize) }
        var mask: [UInt8] = [1, 1, 1, 1]
        var rows: [UInt32] = [0, 1]

        withMutableShardPointers(&dataBufs) { dPtrs in
            withConstShardPointers(originals) { cPtrs in
                withMutableShardPointers(&parityBufs) { pMut in
                    XCTAssertFalse(dish_rs_encode_parity_vandermonde(0, shardSize, cPtrs, parityCount, pMut))
                    XCTAssertFalse(dish_rs_encode_parity_vandermonde(256, shardSize, cPtrs, parityCount, pMut))
                    XCTAssertFalse(dish_rs_encode_parity_vandermonde(blockSize, shardSize, cPtrs, 0, pMut))
                    XCTAssertFalse(dish_rs_encode_parity_vandermonde(250, shardSize, cPtrs, 10, pMut))
                    XCTAssertFalse(dish_rs_encode_parity_vandermonde(blockSize, 0, cPtrs, parityCount, pMut))
                    XCTAssertTrue(dish_rs_encode_parity_vandermonde(blockSize, shardSize, cPtrs, parityCount, pMut))
                }
            }
            withConstShardPointers(parityBufs) { pPtrs in
                XCTAssertFalse(dish_rs_rebuild_block_vandermonde(0, shardSize, dPtrs, &mask, parityCount, pPtrs, &rows))
                XCTAssertFalse(dish_rs_rebuild_block_vandermonde(256, shardSize, dPtrs, &mask, parityCount, pPtrs, &rows))
                XCTAssertFalse(dish_rs_rebuild_block_vandermonde(blockSize, 0, dPtrs, &mask, parityCount, pPtrs, &rows))
                XCTAssertTrue(dish_rs_rebuild_block_vandermonde(blockSize, shardSize, dPtrs, &mask, parityCount, pPtrs, &rows))
            }
        }

        dataBufs[0] = [UInt8](repeating: 0, count: shardSize)
        dataBufs[2] = [UInt8](repeating: 0, count: shardSize)
        mask = [0, 1, 0, 1]
        var badRows: [UInt32] = [252, 253]
        var dupRows: [UInt32] = [0, 0]
        withMutableShardPointers(&dataBufs) { dPtrs in
            withConstShardPointers(parityBufs) { pPtrs in
                XCTAssertFalse(dish_rs_rebuild_block_vandermonde(blockSize, shardSize, dPtrs, &mask, 1, pPtrs, &rows))
                XCTAssertFalse(dish_rs_rebuild_block_vandermonde(blockSize, shardSize, dPtrs, &mask, parityCount, pPtrs, &badRows))
                XCTAssertFalse(dish_rs_rebuild_block_vandermonde(blockSize, shardSize, dPtrs, &mask, parityCount, pPtrs, &dupRows))
                XCTAssertTrue(dish_rs_rebuild_block_vandermonde(blockSize, shardSize, dPtrs, &mask, parityCount, pPtrs, &rows))
            }
        }
        XCTAssertEqual(dataBufs, originals)
    }

    func testCauchyReedSolomonRebuildAndGuards() {
        let blockSize: UInt32 = 4, shardSize = 48
        var dataBufs = sampleShards(count: Int(blockSize), size: shardSize)
        let originals = dataBufs
        let parity = makeCauchyParity(originals: originals, rows: 2)
        var rows: [UInt32] = [0, 1]
        var badRows: [UInt32] = [254, 255]
        var mask: [UInt8] = [1, 0, 1, 0]

        dataBufs[1] = [UInt8](repeating: 0, count: shardSize)
        dataBufs[3] = [UInt8](repeating: 0, count: shardSize)
        withMutableShardPointers(&dataBufs) { dPtrs in
            withConstShardPointers(parity) { pPtrs in
                var dupRows: [UInt32] = [0, 0]
                XCTAssertFalse(dish_rs_rebuild_block(0, shardSize, dPtrs, &mask, 2, pPtrs, &rows))
                XCTAssertFalse(dish_rs_rebuild_block(256, shardSize, dPtrs, &mask, 2, pPtrs, &rows))
                XCTAssertFalse(dish_rs_rebuild_block(blockSize, 0, dPtrs, &mask, 2, pPtrs, &rows))
                XCTAssertFalse(dish_rs_rebuild_block(blockSize, shardSize, dPtrs, &mask, 1, pPtrs, &rows))
                XCTAssertFalse(dish_rs_rebuild_block(blockSize, shardSize, dPtrs, &mask, 2, pPtrs, &badRows))
                XCTAssertFalse(dish_rs_rebuild_block(blockSize, shardSize, dPtrs, &mask, 2, pPtrs, &dupRows))
                XCTAssertTrue(dish_rs_rebuild_block(blockSize, shardSize, dPtrs, &mask, 2, pPtrs, &rows))
                mask = [1, 1, 1, 1]
                XCTAssertTrue(dish_rs_rebuild_block(blockSize, shardSize, dPtrs, &mask, 2, pPtrs, &rows))
            }
        }
        XCTAssertEqual(dataBufs, originals)
    }

    func testAudioRingExactOverflowMuteAndUnderrun() throws {
        let ring = try XCTUnwrap(dish_audio_ring_create(256, 4))
        defer { dish_audio_ring_destroy(ring) }
        XCTAssertEqual(dish_audio_ring_channels(ring), 2)
        let stereo = try XCTUnwrap(dish_audio_ring_create(256, 2))
        defer { dish_audio_ring_destroy(stereo) }
        XCTAssertEqual(dish_audio_ring_channels(stereo), 2)
        XCTAssertFalse(dish_audio_ring_is_local_muted(ring))

        dish_audio_ring_set_resampling_enabled(ring, false)
        let block = [Float](repeating: 0.5, count: 240 * 2)
        var out = [Float](repeating: -1, count: 240 * 2)
        XCTAssertEqual(dish_audio_ring_write(ring, block, 0), 0)
        dish_audio_ring_read_exact(ring, &out, 0)
        dish_audio_ring_read_exact(ring, &out, 240)
        XCTAssertEqual(out[0], 0.0)

        for _ in 0 ..< 4 {
            XCTAssertEqual(dish_audio_ring_write(ring, block, 240), 240)
        }
        XCTAssertEqual(dish_audio_ring_write(ring, block, 240), 0)
        XCTAssertEqual(dish_audio_ring_overflows(ring), 1)
        dish_audio_ring_read_exact(ring, &out, 240)
        XCTAssertEqual(out[0], 0.5)
        dish_audio_ring_set_local_muted(ring, true)
        XCTAssertTrue(dish_audio_ring_is_local_muted(ring))
        dish_audio_ring_read_exact(ring, &out, 240)
        XCTAssertEqual(out[0], 0.0)
        for _ in 0 ..< 3 {
            dish_audio_ring_read_exact(ring, &out, 240)
        }
        XCTAssertGreaterThanOrEqual(dish_audio_ring_underruns(ring), 1)
    }

    func testAudioRingResampledCatchupClearAndReset() throws {
        let surround = try XCTUnwrap(dish_audio_ring_create(4096, 6))
        defer { dish_audio_ring_destroy(surround) }
        XCTAssertEqual(dish_audio_ring_channels(surround), 6)
        let ring71 = try XCTUnwrap(dish_audio_ring_create(4096, 8))
        defer { dish_audio_ring_destroy(ring71) }
        XCTAssertEqual(dish_audio_ring_channels(ring71), 8)
        let block6 = [Float](repeating: 0.25, count: 240 * 6)
        var out6 = [Float](repeating: 0, count: 240 * 6)
        var bigOut6 = [Float](repeating: 0, count: 500 * 6)

        dish_audio_ring_read_resampled(surround, &out6, 0)
        dish_audio_ring_read_resampled(surround, &out6, 240)
        // Exercise startup gate where available >= 384 but < frame_count + 4.
        _ = dish_audio_ring_write(surround, block6, 240)
        _ = dish_audio_ring_write(surround, block6, 240)
        dish_audio_ring_read_resampled(surround, &bigOut6, 500)
        // Drive high-water catch-up (> 1920 frames) and PI integral clamping.
        for _ in 0 ..< 12 {
            _ = dish_audio_ring_write(surround, block6, 240)
        }
        dish_audio_ring_read_resampled(surround, &out6, 240)
        XCTAssertGreaterThan(dish_audio_ring_current_rate(surround), 0.99)
        dish_audio_ring_set_local_muted(surround, true)
        dish_audio_ring_read_resampled(surround, &out6, 240)
        XCTAssertEqual(out6[0], 0.0)
        dish_audio_ring_clear(surround)
        XCTAssertEqual(dish_audio_ring_queued_frames(surround), 0)
        dish_audio_ring_read_resampled(surround, &out6, 240)
        // Resampling-disabled redirect path in read_resampled.
        dish_audio_ring_set_resampling_enabled(surround, false)
        dish_audio_ring_read_resampled(surround, &out6, 240)
        dish_audio_ring_reset_stopped(surround)
        XCTAssertEqual(dish_audio_ring_queued_frames(surround), 0)
    }

    func testRealtimePolicySocketQosAndLoopbackUdpBatch() {
        XCTAssertFalse(dish_enter_time_constraint(0, 0))
        // Exercise THREAD_TIME_CONSTRAINT_POLICY on a throwaway thread so we never
        // alter the shared XCTest main thread's Mach scheduling policy.
        let done = DispatchSemaphore(value: 0)
        Thread.detachNewThread {
            _ = dish_enter_time_constraint(5_000_000, 0)
            _ = dish_enter_time_constraint(5_000_000, 4_000_000)
            _ = dish_enter_time_constraint(5_000_000, 1_000_000)
            done.signal()
        }
        XCTAssertEqual(done.wait(timeout: .now() + 5), .success)
        XCTAssertFalse(dish_socket_set_service_type(-1, DISH_NET_SERVICE_VI))

        let rx = socket(AF_INET, SOCK_DGRAM, 0)
        let tx = socket(AF_INET, SOCK_DGRAM, 0)
        XCTAssertGreaterThanOrEqual(rx, 0)
        XCTAssertGreaterThanOrEqual(tx, 0)
        defer {
            close(rx)
            close(tx)
        }
        _ = dish_socket_set_service_type(tx, DISH_NET_SERVICE_VO)
        _ = dish_socket_set_service_type(rx, DISH_NET_SERVICE_VI)

        var addr = bindLoopbackUdp(rx)
        let boundLen = socklen_t(MemoryLayout<sockaddr_in>.size)
        var recvBuf = [UInt8](repeating: 0, count: 40 * 32)
        var recvLens = [Int](repeating: 0, count: 40)
        XCTAssertEqual(dish_udp_recv_batch(-1, &recvBuf, 32, 4, &recvLens), 0)
        XCTAssertEqual(dish_udp_recv_batch(rx, &recvBuf, 32, 0, &recvLens), 0)
        XCTAssertEqual(dish_udp_recv_batch(rx, &recvBuf, 0, 4, &recvLens), 0)
        XCTAssertEqual(dish_udp_recv_batch(rx, &recvBuf, 32, 40, &recvLens), 0)

        let sendBuf = [UInt8](repeating: 0xAB, count: 3 * 32)
        let sendLens: [Int] = [4, 6, 8]
        XCTAssertEqual(withUnsafePointer(to: &addr) { dish_udp_send_batch_ipv4(-1, sendBuf, 32, sendLens, 3, $0, boundLen) }, 0)
        XCTAssertEqual(withUnsafePointer(to: &addr) { dish_udp_send_batch_ipv4(tx, sendBuf, 32, sendLens, 0, $0, boundLen) }, 0)
        XCTAssertEqual(withUnsafePointer(to: &addr) { dish_udp_send_batch_ipv4(tx, sendBuf, 0, sendLens, 3, $0, boundLen) }, 0)
        let sent = withUnsafePointer(to: &addr) { dish_udp_send_batch_ipv4(tx, sendBuf, 32, sendLens, 3, $0, boundLen) }
        XCTAssertEqual(sent, 3)

        var totalReceived: UInt32 = 0
        for _ in 0 ..< 20 where totalReceived < 3 {
            totalReceived += dish_udp_recv_batch(rx, &recvBuf, 32, 4, &recvLens)
        }
        XCTAssertEqual(totalReceived, 3)
    }
}

private extension DishAtomicsTests {

    func sampleShards(count: Int, size: Int) -> [[UInt8]] {
        var shards: [[UInt8]] = []
        shards.reserveCapacity(count)
        for idx in 0 ..< count {
            var shard = [UInt8](repeating: 0, count: size)
            for pos in 0 ..< size {
                shard[pos] = UInt8((idx * 37 + pos * 11 + 3) & 0xFF)
            }
            shards.append(shard)
        }
        return shards
    }

    func makeCauchyParity(originals: [[UInt8]], rows: Int) -> [[UInt8]] {
        let shardSize = originals.first?.count ?? 0
        return (0 ..< rows).map { row in
            var out = [UInt8](repeating: 0, count: shardSize)
            out.withUnsafeMutableBufferPointer { oBuf in
                for pos in 0 ..< originals.count {
                    let coeff = dish_gf256_inv(UInt8((255 - row) ^ pos))
                    originals[pos].withUnsafeBufferPointer { sBuf in
                        if let dPtr = oBuf.baseAddress, let sPtr = sBuf.baseAddress {
                            dish_gf256_muladd(dPtr, sPtr, shardSize, coeff)
                        }
                    }
                }
            }
            return out
        }
    }

    func bindLoopbackUdp(_ fd: Int32) -> sockaddr_in {
        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = 0
        addr.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))
        let bindRc = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        XCTAssertEqual(bindRc, 0)
        var boundLen = socklen_t(MemoryLayout<sockaddr_in>.size)
        let nameRc = withUnsafeMutablePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.getsockname(fd, $0, &boundLen)
            }
        }
        XCTAssertEqual(nameRc, 0)
        return addr
    }

    func withMutableShardPointers(_ bufs: inout [[UInt8]], _ body: ([UnsafeMutablePointer<UInt8>]) -> Void) {
        let count = bufs.count
        let stride = bufs.first?.count ?? 0
        guard count > 0, stride > 0 else { return }
        var flat = [UInt8](repeating: 0, count: count * stride)
        for idx in 0 ..< count {
            flat.replaceSubrange((idx * stride) ..< ((idx + 1) * stride), with: bufs[idx])
        }
        flat.withUnsafeMutableBufferPointer { raw in
            guard let base = raw.baseAddress else { return }
            let ptrs = (0 ..< count).map { base.advanced(by: $0 * stride) }
            body(ptrs)
        }
        for idx in 0 ..< count {
            bufs[idx] = Array(flat[(idx * stride) ..< ((idx + 1) * stride)])
        }
    }

    func withConstShardPointers(_ bufs: [[UInt8]], _ body: ([UnsafePointer<UInt8>]) -> Void) {
        let count = bufs.count
        let stride = bufs.first?.count ?? 0
        guard count > 0, stride > 0 else { return }
        var flat = [UInt8](repeating: 0, count: count * stride)
        for idx in 0 ..< count {
            flat.replaceSubrange((idx * stride) ..< ((idx + 1) * stride), with: bufs[idx])
        }
        flat.withUnsafeBufferPointer { raw in
            guard let base = raw.baseAddress else { return }
            let ptrs = (0 ..< count).map { base.advanced(by: $0 * stride) }
            body(ptrs)
        }
    }
}
