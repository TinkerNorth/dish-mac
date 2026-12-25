// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.
//
// Zero-copy decoded frame mailbox (`CVPixelBuffer` from VideoToolbox -> Metal)
// and lock-free SPSC decode-completion ring (`VideoToolbox` callback ->
// `ScreenMediaSession` receive/report loop).

import CoreVideo
import Foundation

/// One zero-copy decoded NV12 video frame ready for Metal presentation.
package final class ScreenDecodedFrame: @unchecked Sendable {
    package let pixelBuffer: CVPixelBuffer
    package let frameNumber: UInt32
    package let width: Int
    package let height: Int
    package let deliveredAtUs: UInt64

    package init(
        pixelBuffer: CVPixelBuffer,
        frameNumber: UInt32,
        deliveredAtUs: UInt64
    ) {
        self.pixelBuffer = pixelBuffer
        self.frameNumber = frameNumber
        width = CVPixelBufferGetWidth(pixelBuffer)
        height = CVPixelBufferGetHeight(pixelBuffer)
        self.deliveredAtUs = deliveredAtUs
    }
}

/// Lock-free newest-frame mailbox bridging `VideoToolboxDecoder` output to
/// `PictureMetalRenderer`. Publishing replaces any unconsumed frame cleanly;
/// the consumer retains the last drawn frame so pauses keep showing it.
package final class ScreenFrameMailbox: Sendable {
    private let mailbox = Mailbox<ScreenDecodedFrame>()
    private let sequenceWord = AtomicWord.allocate(0)

    package init() {}

    deinit {
        sequenceWord.deallocate()
    }

    /// Publish a freshly decoded frame from VideoToolbox's output callback.
    package func publish(_ frame: ScreenDecodedFrame) {
        mailbox.post(frame)
        sequenceWord.fetchAdd(1)
    }

    /// Consume the newest frame if one arrived since the last draw.
    package func takeLatest() -> ScreenDecodedFrame? {
        mailbox.take()
    }

    /// Monotonic counter incremented on every published frame.
    package var publishedCount: Int64 {
        sequenceWord.load()
    }

    /// Discard any unconsumed pending frame (e.g. on stream stop).
    package func clear() {
        _ = mailbox.take()
    }
}

/// Outcome pushed from `VideoToolboxDecoder` back to `ScreenMediaSession`
/// without taking a lock on either thread.
enum DecodeCompletionEvent: Sendable {
    case decoded(frame: UInt32, completeAtUs: UInt64, outputAtUs: UInt64, width: Int, height: Int)
    case failed
}

/// Bounded lock-free SPSC ring carrying decoder completion events to the
/// `mediaReceive` poll loop.
final class DecodeCompletionRing: @unchecked Sendable {
    private static let capacity = 64

    private let storage: UnsafeMutablePointer<DecodeCompletionEvent?>
    private let readPos = AtomicWord.allocate(0)
    private let writePos = AtomicWord.allocate(0)

    init() {
        storage = UnsafeMutablePointer<DecodeCompletionEvent?>.allocate(capacity: Self.capacity)
        storage.initialize(repeating: nil, count: Self.capacity)
    }

    deinit {
        storage.deinitialize(count: Self.capacity)
        storage.deallocate()
        readPos.deallocate()
        writePos.deallocate()
    }

    /// Producer (VideoToolbox decode callback): push without locking.
    func push(_ event: DecodeCompletionEvent) {
        let written = writePos.loadRelaxed()
        let read = readPos.load()
        guard Int(written - read) < Self.capacity else { return }
        storage[Int(written) & (Self.capacity - 1)] = event
        writePos.store(written + 1)
    }

    /// Consumer (`mediaReceive` loop): pop next event, or nil when empty.
    func pop() -> DecodeCompletionEvent? {
        let read = readPos.loadRelaxed()
        let written = writePos.load()
        guard read < written else { return nil }
        let idx = Int(read) & (Self.capacity - 1)
        let event = storage[idx]
        storage[idx] = nil
        readPos.store(read + 1)
        return event
    }
}
