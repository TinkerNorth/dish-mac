// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import Foundation
import XCTest
@testable import DishEngine

/// Lock-law verification for the Core Audio real-time audio hot threads
/// (`.audioDecode` output render and `.audioCapture` mic input push):
/// both must execute with zero locks under `-DLOCK_STATS`.
@MainActor
final class AudioLockLawTests: XCTestCase {

    #if LOCK_STATS
    func testEachAudioHotThreadTakesNoLocks() throws {
        let run = try runTheAudioHotPaths()
        XCTAssertGreaterThan(run.speakerPlayed, 0, "speaker frames decoded and rendered")
        XCTAssertGreaterThan(run.hapticPlayed, 0, "haptic frames decoded and rendered")
        XCTAssertGreaterThan(run.micSent, 0, "microphone windows captured and encoded")
        let snapshot = run.snapshot
        XCTAssertEqual(snapshot.acquired(by: .audioDecode), [], "AudioDecode must take zero locks")
        XCTAssertEqual(snapshot.acquired(by: .audioCapture), [], "AudioCapture must take zero locks")
        XCTAssertEqual(Set(snapshot.blocking.keys.map { "\($0.first) > \($0.second)" }), [], "no locks held across blocking calls")
        XCTAssertEqual(Set(snapshot.edges.keys.map { "\($0.first) > \($0.second)" }), [], "no nested locks on audio paths")
    }

    private struct AudioRun {
        let snapshot: LockStatsSnapshot
        let speakerPlayed: Int
        let hapticPlayed: Int
        let micSent: Int
    }

    private func runTheAudioHotPaths() throws -> AudioRun {
        let playout = LanePlayout()
        playout.setLanes(speaker: true, haptic: true)
        let capture = MicCapture()
        let delivered = AtomicInt(0)
        capture.onWindow = { _ in _ = delivered.incrementAndGet() }
        capture.onLevel = { _ in }
        capture.setDelivering(true)
        capture.setMetering(true)

        let stereoEncoder = try XCTUnwrap(OpusEncoder(channels: 2, bitrate: AudioWire.speakerBitrate))
        let stereoTone = (0 ..< AudioWire.samplesPerChannel * 2).map { 0.25 * sinf(2 * .pi * 440 * Float($0 / 2) / 48000) }
        let opusPacket = try XCTUnwrap(stereoEncoder.encode(stereoTone))
        let monoTone = (0 ..< AudioWire.samplesPerChannel).map { 0.25 * sinf(2 * .pi * 440 * Float($0) / 48000) }

        resetLockStats()
        let group = DispatchGroup()
        let stop = AtomicBool(false)
        startReceiveAudioEnqueuer(playout: playout, opusPacket: opusPacket, group: group)
        startAudioDecodeRenderer(playout: playout, stop: stop, group: group)
        startAudioCapturePusher(capture: capture, monoTone: monoTone, stop: stop, group: group)

        XCTAssertEqual(group.wait(timeout: .now() + 60), .success, "audio hot-path producers finished")
        Thread.sleep(forTimeInterval: 0.3)
        let snapshot = lockStatsSnapshot()
        let speakerPlayed = playout.counters(.speaker).played
        let hapticPlayed = playout.counters(.haptic).played
        let micSent = delivered.get()
        playout.clear()
        capture.setDelivering(false)
        capture.setMetering(false)
        return AudioRun(snapshot: snapshot, speakerPlayed: speakerPlayed, hapticPlayed: hapticPlayed, micSent: micSent)
    }

    private func startReceiveAudioEnqueuer(playout: LanePlayout, opusPacket: Data, group: DispatchGroup) {
        group.enter()
        startAudioThread {
            ThreadRole.receive.enterThread()
            for seq in UInt16(0) ..< 120 {
                playout.enqueue(.speaker, AudioFrame(controllerIndex: 0, seq: seq, opus: opusPacket))
                playout.enqueue(.haptic, AudioFrame(controllerIndex: 0, seq: seq, opus: opusPacket))
                Thread.sleep(forTimeInterval: 0.005)
            }
            group.leave()
        }
    }

    private func startAudioDecodeRenderer(playout: LanePlayout, stop: AtomicBool, group: DispatchGroup) {
        group.enter()
        startAudioThread {
            ThreadRole.audioDecode.enterThread()
            let scratch = UnsafeMutablePointer<Float>.allocate(capacity: AudioWire.samplesPerChannel * 4)
            defer { scratch.deallocate() }
            while !stop.get() {
                playout.render(into: scratch, frames: AudioWire.samplesPerChannel, channels: 4)
                Thread.sleep(forTimeInterval: 0.005)
            }
            group.leave()
        }
    }

    private func startAudioCapturePusher(capture: MicCapture, monoTone: [Float], stop: AtomicBool, group: DispatchGroup) {
        group.enter()
        startAudioThread {
            ThreadRole.audioCapture.enterThread()
            monoTone.withUnsafeBufferPointer { buf in
                guard let base = buf.baseAddress else { return }
                for _ in 0 ..< 80 {
                    capture.push(base, frames: AudioWire.samplesPerChannel)
                    Thread.sleep(forTimeInterval: 0.005)
                }
            }
            stop.set(true)
            group.leave()
        }
    }

    private func startAudioThread(_ body: @escaping @Sendable () -> Void) {
        let thread = Thread(block: body)
        thread.qualityOfService = .userInteractive
        thread.start()
    }
    #endif
}
