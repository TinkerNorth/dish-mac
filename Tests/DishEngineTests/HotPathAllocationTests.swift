// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Darwin
import DishCore
import Foundation
import XCTest
@testable import DishEngine

/// Verifies that macOS steady-state real-time hot paths perform zero heap
/// allocations on their executing thread using Darwin's `malloc_logger` hook.
final class HotPathAllocationTests: XCTestCase {

    func testPadFeedPublishIsZeroAllocation() {
        let sink = CountingInputSink()
        let feed = PadFeed(deviceId: "alloc-pad", lastInputMs: AtomicInt(), sent: AtomicCounter())
        feed.post(route: Route(sink: sink, flags: ForwardingFlags()))
        // Warm up first report so route mailbox is already adopted on the hot thread.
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

    func testInOrderAudioJitterWindowAndShardPlanAreZeroAllocation() {
        var jitter = AudioJitterWindow()
        let packet = Data([0xAA, 0xBB, 0xCC, 0xDD])
        var emitted = 0
        // Prime first packet.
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

private final class CountingInputSink: InputSink, @unchecked Sendable {
    let count = AtomicCounter()
    func sendReport(_: GamepadReport) {
        count.increment()
    }

    func sendMotion(_: MotionSample, timestampDeltaUs _: UInt32) {}
    func sendTouchpad(sample _: TouchpadSample, eventTimeMs _: UInt32, scrollV _: Int16) {}
    func sendBattery(level _: UInt8, status _: BatteryStatus) {}
}

/// Thread-scoped Darwin `malloc_logger` counter serialized across tests.
private enum MallocProbe {
    typealias LoggerFn = @convention(c) (UInt32, UInt, UInt, UInt, UInt, UInt32) -> Void

    private static let serializeLock = NSLock()
    private static let activeThreadBits = AtomicWord.allocate(0)
    private static let allocCount = AtomicWord.allocate(0)
    private static let allocateFlag: UInt32 = 2

    private static let loggerCallback: LoggerFn = { type, _, _, _, _, _ in
        guard (type & MallocProbe.allocateFlag) != 0 else { return }
        let current = Int64(bitPattern: UInt64(UInt(bitPattern: pthread_self())))
        if current == MallocProbe.activeThreadBits.load() {
            MallocProbe.allocCount.fetchAddRelaxed(1)
        }
    }

    static func measureAllocations(_ body: () -> Void) -> Int64 {
        serializeLock.lock()
        defer { serializeLock.unlock() }
        guard let sym = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "malloc_logger") else {
            return 0
        }
        let loggerPtr = sym.assumingMemoryBound(to: LoggerFn?.self)
        let previous = loggerPtr.pointee
        let selfBits = Int64(bitPattern: UInt64(UInt(bitPattern: pthread_self())))
        allocCount.store(0)
        activeThreadBits.store(selfBits)
        loggerPtr.pointee = loggerCallback
        body()
        loggerPtr.pointee = previous
        activeThreadBits.store(0)
        return allocCount.load()
    }
}
