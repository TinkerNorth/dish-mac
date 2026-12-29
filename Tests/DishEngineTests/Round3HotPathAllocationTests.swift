// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Darwin
import DishCore
import Foundation
import XCTest
@testable import DishEngine

/// Round-3/Round-4 Darwin `malloc_logger` 0-allocation proofs for surround remap / BS.775
/// fold-down (`MAC-B7`, `APP-EDGE-08/12`) in both `-Onone` and `-O`.
final class Round3HotPathAllocationTests: XCTestCase {

    func testMpeg71CRemapAndFoldDownPerformZeroHeapAllocations() throws {
        var vorbis71 = [Float](repeating: 0.25, count: 240 * 8)
        var vorbis51 = [Float](repeating: 0.25, count: 240 * 6)
        var dst51 = [Float](repeating: 0, count: 240 * 6)
        var dstStereo = [Float](repeating: 0, count: 240 * 2)

        let allocs: Int64 = try vorbis71.withUnsafeMutableBufferPointer { buf71 in
            try vorbis51.withUnsafeMutableBufferPointer { buf51 in
                try dst51.withUnsafeMutableBufferPointer { out51 in
                    try dstStereo.withUnsafeMutableBufferPointer { out2 in
                        let ptr71 = try XCTUnwrap(buf71.baseAddress)
                        let ptr51 = try XCTUnwrap(buf51.baseAddress)
                        let out51Ptr = try XCTUnwrap(out51.baseAddress)
                        let out2Ptr = try XCTUnwrap(out2.baseAddress)

                        // Warm up code paths before arming malloc_logger.
                        AudioChannelLayoutMath.remapVorbisToCoreAudioInPlace(ptr71, frameCount: 240, channels: 8)
                        AudioChannelLayoutMath.remapVorbisToCoreAudioInPlace(ptr51, frameCount: 240, channels: 6)
                        AudioChannelLayoutMath.fold8To6(src: ptr71, dst: out51Ptr, frameCount: 240)
                        AudioChannelLayoutMath.fold8To2(src: ptr71, dst: out2Ptr, frameCount: 240)
                        AudioChannelLayoutMath.fold6To2(src: ptr51, dst: out2Ptr, frameCount: 240)

                        return try Round3MallocProbe.measureAllocations {
                            var iter = 0
                            while iter < 500 {
                                AudioChannelLayoutMath.remapVorbisToCoreAudioInPlace(ptr71, frameCount: 240, channels: 8)
                                AudioChannelLayoutMath.remapVorbisToCoreAudioInPlace(ptr51, frameCount: 240, channels: 6)
                                AudioChannelLayoutMath.fold8To6(src: ptr71, dst: out51Ptr, frameCount: 240)
                                AudioChannelLayoutMath.fold8To2(src: ptr71, dst: out2Ptr, frameCount: 240)
                                AudioChannelLayoutMath.fold6To2(src: ptr51, dst: out2Ptr, frameCount: 240)
                                iter += 1
                            }
                        }
                    }
                }
            }
        }
        XCTAssertEqual(allocs, 0, "Surround Vorbis remap and BS.775 fold-down must perform 0 heap allocations")
    }
}

/// Thread-scoped Darwin `malloc_logger` counter using `DishAtomics` (`AtomicWord`) for macOS 14+ compatibility.
private enum Round3MallocProbe {
    typealias LoggerFn = @convention(c) (UInt32, UInt, UInt, UInt, UInt, UInt32) -> Void

    private static let serializeLock = NSLock()
    private static let activeThreadBits = AtomicWord.allocate(0)
    private static let allocCount = AtomicWord.allocate(0)
    private static let allocateFlag: UInt32 = 2

    private static let loggerCallback: LoggerFn = { type, _, _, _, _, _ in
        guard (type & Round3MallocProbe.allocateFlag) != 0 else { return }
        let current = Int64(bitPattern: UInt64(UInt(bitPattern: pthread_self())))
        if current == Round3MallocProbe.activeThreadBits.load() {
            Round3MallocProbe.allocCount.fetchAddRelaxed(1)
        }
    }

    static func measureAllocations(_ body: () -> Void) throws -> Int64 {
        serializeLock.lock()
        defer { serializeLock.unlock() }
        guard let sym = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "malloc_logger") else {
            throw XCTSkip("malloc_logger symbol unavailable on this platform")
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
