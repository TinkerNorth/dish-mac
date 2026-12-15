// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import Foundation
import XCTest
@testable import DishEngine

/// Stress tests proving zero audio wedging under concurrent enqueue/decode,
/// lock-free SPSC ring rendering, and RT mic capture/drain.
final class AudioLanesStressTests: XCTestCase {

    func testLanePlayoutNeverWedgesUnderConcurrentEnqueueAndDecode() throws {
        let playout = LanePlayout()
        playout.setLanes(speaker: true, haptic: true)
        let encoder = try XCTUnwrap(OpusEncoder(channels: 2, bitrate: AudioWire.speakerBitrate))
        let tone = (0 ..< AudioWire.samplesPerChannel * 2).map { 0.2 * sinf(2 * .pi * 440 * Float($0 / 2) / 48000) }
        let packet = try XCTUnwrap(encoder.encode(tone))

        let stopRender = AtomicBool(false)
        let group = DispatchGroup()

        group.enter()
        DispatchQueue.global(qos: .userInteractive).async {
            let buffer = UnsafeMutablePointer<Float>.allocate(capacity: AudioWire.samplesPerChannel * 4)
            defer { buffer.deallocate() }
            while !stopRender.get() {
                playout.render(into: buffer, frames: AudioWire.samplesPerChannel, channels: 4)
                Thread.sleep(forTimeInterval: 0.001)
            }
            group.leave()
        }

        // Flood far beyond queueDepth from concurrent producers to expose any
        // non-atomic pending-counter drift that would wedge enqueue permanently.
        for producer in 0 ..< 2 {
            group.enter()
            DispatchQueue.global(qos: .userInteractive).async {
                let lane: LanePlayout.Lane = producer == 0 ? .speaker : .haptic
                for seq in UInt16(0) ..< 1500 {
                    playout.enqueue(lane, AudioFrame(controllerIndex: 0, seq: seq, opus: packet))
                }
                group.leave()
            }
        }

        // Wait for producers while renderer drains, then verify fresh frames still decode.
        Thread.sleep(forTimeInterval: 0.4)
        stopRender.set(true)
        XCTAssertEqual(group.wait(timeout: .now() + 10), .success)

        let before = playout.counters(.speaker).played
        playout.restart()
        for seq in UInt16(0) ..< 5 {
            playout.enqueue(.speaker, AudioFrame(controllerIndex: 0, seq: seq, opus: packet))
        }
        let deadline = Date().addingTimeInterval(3)
        while playout.counters(.speaker).played < before + 5, Date() < deadline {
            Thread.sleep(forTimeInterval: 0.01)
        }
        XCTAssertGreaterThanOrEqual(
            playout.counters(.speaker).played,
            before + 5,
            "playout must continue decoding after heavy burst without pending-counter wedging"
        )
        playout.clear()
    }

    func testMicCaptureRingDrainsCleanlyUnderConcurrentPush() {
        let capture = MicCapture()
        let encoded = AtomicInt(0)
        capture.onWindow = { opus in
            if !opus.isEmpty {
                _ = encoded.incrementAndGet()
            }
        }
        capture.setDelivering(true)

        let chunk = (0 ..< 240).map { 0.25 * sinf(2 * .pi * 440 * Float($0) / 48000) }
        chunk.withUnsafeBufferPointer { buf in
            guard let base = buf.baseAddress else { return }
            // 160 chunks × 240 frames = 40 full 960-sample windows, spaced slightly
            // so the consumer drains continuously without dropping.
            for _ in 0 ..< 160 {
                capture.push(base, frames: 240)
                Thread.sleep(forTimeInterval: 0.001)
            }
        }

        let deadline = Date().addingTimeInterval(3)
        while encoded.get() < 20, Date() < deadline {
            Thread.sleep(forTimeInterval: 0.01)
        }
        capture.setDelivering(false)
        XCTAssertGreaterThanOrEqual(encoded.get(), 20, "mic SPSC ring must continuously deliver encoded windows")
    }

    func testWindowRingSpscCushionAndInterleavedRead() {
        let ring = WindowRing(channels: 2, capacityWindows: 4)
        let windowA = [Float](repeating: 0.25, count: AudioWire.samplesPerChannel * 2)
        let windowB = [Float](repeating: 0.5, count: AudioWire.samplesPerChannel * 2)
        ring.write(windowA)
        XCTAssertEqual(ring.queuedWindows, 1)

        var out = [Float](repeating: 1.0, count: AudioWire.samplesPerChannel * 4)
        out.withUnsafeMutableBufferPointer { buf in
            guard let base = buf.baseAddress else { return }
            base.update(repeating: 0, count: buf.count)
            ring.readInterleaved(into: base, frames: AudioWire.samplesPerChannel, destChannels: 4, channelOffset: 0)
        }
        XCTAssertEqual(out[0], 0, "one window waits on the 2-window cushion")

        ring.write(windowB)
        XCTAssertEqual(ring.queuedWindows, 2)
        out.withUnsafeMutableBufferPointer { buf in
            guard let base = buf.baseAddress else { return }
            base.update(repeating: 0, count: buf.count)
            ring.readInterleaved(into: base, frames: AudioWire.samplesPerChannel, destChannels: 4, channelOffset: 2)
        }
        XCTAssertEqual(out[0], 0)
        XCTAssertEqual(out[2], 0.25, accuracy: 0.0001)
        XCTAssertEqual(out[3], 0.25, accuracy: 0.0001)
        XCTAssertEqual(ring.queuedWindows, 1)

        ring.clear()
        XCTAssertEqual(ring.queuedWindows, 0)
    }
}
