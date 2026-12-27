// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Darwin
import Foundation

/// Hands the newest object from the threads that post to the one thread that
/// reads it, without a lock. A post replaces, and releases, an object the
/// reader has not taken; a take moves the newest one out, so each object is
/// owned by the slot or by the reader and never by both. The reader's check
/// for mail is one relaxed load.
package final class Mailbox<Value: AnyObject>: Sendable {
    private let slot = AtomicWord.allocatePadded()

    package init() {}

    deinit {
        releaseObject(slot.exchange(0), as: Value.self)
        slot.deallocatePadded()
    }

    /// True when the box was empty, so nothing the reader had not taken was
    /// replaced.
    @discardableResult
    package func post(_ value: Value) -> Bool {
        let replaced = slot.exchange(retainedBits(value))
        releaseObject(replaced, as: Value.self)
        return replaced == 0
    }

    package var hasMail: Bool {
        slot.loadRelaxed() != 0
    }

    /// The newest object posted since the last take, or nil.
    package func take() -> Value? {
        guard hasMail, let raw = UnsafeRawPointer(bitPattern: Int(slot.exchange(0))) else { return nil }
        return Unmanaged<Value>.fromOpaque(raw).takeRetainedValue()
    }
}

/// The one object a reader thread keeps after taking it from a mailbox. Only
/// that thread replaces it, so its reads borrow it without a retain race;
/// it is released when replaced and when the holder goes.
package final class ReaderHeld<Value: AnyObject & Sendable>: Sendable {
    private let slot = AtomicWord.allocatePadded()

    package init() {}

    deinit {
        releaseObject(slot.exchange(0), as: Value.self)
        slot.deallocatePadded()
    }

    /// The reader's own replace; the previous object is released.
    package func replace(with value: Value) {
        releaseObject(slot.exchange(retainedBits(value)), as: Value.self)
    }

    /// What the reader holds, read on the reader's thread.
    package var current: Value? {
        guard let raw = UnsafeRawPointer(bitPattern: Int(slot.loadRelaxed())) else { return nil }
        return Unmanaged<Value>.fromOpaque(raw).takeUnretainedValue()
    }
}

/// Multi-reader wait-free object cell backed by 64 split-refcount slots.
///
/// Any number of concurrent hot threads call `withValue` with ZERO locks, ZERO
/// heap allocations, and ZERO ARC traffic; cold writers swap snapshots under a
/// cold writer lock and defer releasing retired objects until every reader that
/// entered the retiring slot has completed, eliminating use-after-free.
package final class WaitFreeBox<Value: AnyObject & Sendable>: Sendable {
    private static var slotCount: Int {
        64
    }

    private static var indexMask: UInt64 {
        63
    }

    private static var countShift: UInt64 {
        6
    }

    private static var countStep: Int64 {
        1 << countShift
    }

    private struct WriterState: Sendable {
        var freeMask: UInt64 = ~UInt64(1)
        var retired: [Int: UInt64] = [:]
    }

    private let ptrBase: AtomicWord
    private let completedBase: AtomicWord
    private let head = AtomicWord.allocatePadded(0)
    private let writerState: LockedBox<WriterState>

    package init(_ initial: Value? = nil, name: StaticString = "util.waitFreeBox") {
        let ptrs = UnsafeMutablePointer<Int64>.allocate(capacity: Self.slotCount)
        ptrs.initialize(repeating: 0, count: Self.slotCount)
        let completed = UnsafeMutablePointer<Int64>.allocate(capacity: Self.slotCount)
        completed.initialize(repeating: 0, count: Self.slotCount)
        if let initial {
            AtomicWord(address: ptrs).store(retainedBits(initial))
        }
        ptrBase = AtomicWord(address: ptrs)
        completedBase = AtomicWord(address: completed)
        writerState = LockedBox(WriterState(), name: name)
    }

    deinit {
        let ptrWords = ptrBase.address
        let completedWords = completedBase.address
        for idx in 0 ..< Self.slotCount {
            let bits = AtomicWord(address: ptrWords.advanced(by: idx)).exchange(0)
            releaseObject(bits, as: Value.self)
        }
        ptrWords.deinitialize(count: Self.slotCount)
        ptrWords.deallocate()
        completedWords.deinitialize(count: Self.slotCount)
        completedWords.deallocate()
        head.deallocatePadded()
    }

    /// Wait-free multi-reader borrow of the current snapshot.
    package func withValue<Result>(_ body: (Value?) -> Result) -> Result {
        let token = UInt64(bitPattern: head.fetchAdd(Self.countStep))
        let idx = Int(token & Self.indexMask)
        let bits = AtomicWord(address: ptrBase.address.advanced(by: idx)).load()
        let value: Value? = if let raw = UnsafeRawPointer(bitPattern: Int(bits)) {
            Unmanaged<Value>.fromOpaque(raw).takeUnretainedValue()
        } else {
            nil
        }
        defer {
            AtomicWord(address: completedBase.address.advanced(by: idx)).fetchAdd(1)
        }
        return body(value)
    }

    /// Cold writer swap: installs `newValue` and reclaims retired slots whose
    /// in-flight readers have all completed.
    package func store(_ newValue: Value?) {
        let ptrWords = ptrBase.address
        let completedWords = completedBase.address
        let newBits = newValue.map(retainedBits) ?? 0
        while true {
            let installed = writerState.mutate { state -> Bool in
                Self.reclaimRetired(ptrWords: ptrWords, completedWords: completedWords, state: &state)
                guard state.freeMask != 0 else { return false }
                let nextIdx = state.freeMask.trailingZeroBitCount
                state.freeMask &= ~(UInt64(1) << nextIdx)
                AtomicWord(address: completedWords.advanced(by: nextIdx)).storeRelaxed(0)
                AtomicWord(address: ptrWords.advanced(by: nextIdx)).store(newBits)
                let prev = UInt64(bitPattern: head.exchange(Int64(nextIdx)))
                let prevIdx = Int(prev & Self.indexMask)
                let expected = prev >> Self.countShift
                let done = UInt64(bitPattern: AtomicWord(address: completedWords.advanced(by: prevIdx)).load())
                if done == expected {
                    let oldBits = AtomicWord(address: ptrWords.advanced(by: prevIdx)).exchange(0)
                    releaseObject(oldBits, as: Value.self)
                    AtomicWord(address: completedWords.advanced(by: prevIdx)).storeRelaxed(0)
                    state.freeMask |= (UInt64(1) << prevIdx)
                } else {
                    state.retired[prevIdx] = expected
                }
                return true
            }
            if installed {
                return
            }
            blockingRegion("util.waitFreeBoxReclaim")
            usleep(100)
        }
    }

    private static func reclaimRetired(
        ptrWords: UnsafeMutablePointer<Int64>,
        completedWords: UnsafeMutablePointer<Int64>,
        state: inout WriterState
    ) {
        guard !state.retired.isEmpty else { return }
        var finished: [Int] = []
        for (slotIdx, expected) in state.retired {
            let done = UInt64(bitPattern: AtomicWord(address: completedWords.advanced(by: slotIdx)).load())
            guard done == expected else { continue }
            let oldBits = AtomicWord(address: ptrWords.advanced(by: slotIdx)).exchange(0)
            releaseObject(oldBits, as: Value.self)
            AtomicWord(address: completedWords.advanced(by: slotIdx)).storeRelaxed(0)
            state.freeMask |= (UInt64(1) << slotIdx)
            finished.append(slotIdx)
        }
        for slotIdx in finished {
            state.retired.removeValue(forKey: slotIdx)
        }
    }
}

/// Bounded lock-free Vyukov MPSC ring carrying reference-counted `Sendable`
/// control items from any thread to a single consumer without dropping items.
package final class LockFreeObjectRing<Value: AnyObject & Sendable>: Sendable {
    private let capacity: Int
    private let mask: Int
    private let sequencesBase: AtomicWord
    private let objectsBase: AtomicWord
    private let enqueuePos = AtomicWord.allocatePadded(0)
    private let dequeuePos = AtomicWord.allocatePadded(0)

    package init(capacity: Int = 64) {
        var powerOfTwo = 1
        while powerOfTwo < max(capacity, 2) {
            powerOfTwo <<= 1
        }
        self.capacity = powerOfTwo
        mask = powerOfTwo - 1
        let sequences = UnsafeMutablePointer<Int64>.allocate(capacity: powerOfTwo)
        let objects = UnsafeMutablePointer<Int64>.allocate(capacity: powerOfTwo)
        for idx in 0 ..< powerOfTwo {
            sequences.advanced(by: idx).initialize(to: Int64(idx))
            objects.advanced(by: idx).initialize(to: 0)
        }
        sequencesBase = AtomicWord(address: sequences)
        objectsBase = AtomicWord(address: objects)
    }

    deinit {
        while dequeue() != nil {}
        sequencesBase.address.deinitialize(count: capacity)
        sequencesBase.address.deallocate()
        objectsBase.address.deinitialize(count: capacity)
        objectsBase.address.deallocate()
        enqueuePos.deallocatePadded()
        dequeuePos.deallocatePadded()
    }

    package var hasPending: Bool {
        let pos = dequeuePos.loadRelaxed()
        let idx = Int(pos) & mask
        atomicFenceSeqCst()
        return AtomicWord(address: sequencesBase.address.advanced(by: idx)).load() == (pos &+ 1)
    }

    @discardableResult
    package func enqueue(_ value: Value) -> Bool {
        let sequences = sequencesBase.address
        let objects = objectsBase.address
        var pos = enqueuePos.loadRelaxed()
        while true {
            let idx = Int(pos) & mask
            let seqWord = AtomicWord(address: sequences.advanced(by: idx))
            let diff = seqWord.load() &- pos
            if diff == 0 {
                if enqueuePos.compareExchange(expected: pos, desired: pos &+ 1) {
                    objects[idx] = retainedBits(value)
                    seqWord.store(pos &+ 1)
                    atomicFenceSeqCst()
                    return true
                }
                pos = enqueuePos.loadRelaxed()
            } else if diff < 0 {
                return false
            } else {
                pos = enqueuePos.loadRelaxed()
            }
        }
    }

    package func dequeue() -> Value? {
        let sequences = sequencesBase.address
        let objects = objectsBase.address
        let pos = dequeuePos.loadRelaxed()
        let idx = Int(pos) & mask
        let seqWord = AtomicWord(address: sequences.advanced(by: idx))
        guard seqWord.load() == (pos &+ 1) else { return nil }
        let bits = objects[idx]
        objects[idx] = 0
        dequeuePos.storeRelaxed(pos &+ 1)
        seqWord.store(pos &+ Int64(capacity))
        guard let raw = UnsafeRawPointer(bitPattern: Int(bits)) else { return nil }
        return Unmanaged<Value>.fromOpaque(raw).takeRetainedValue()
    }
}

/// Allocates a non-blocking, close-on-exec POSIX self-pipe for waking a `poll()` loop.
func openNonBlockingWakePipe() -> (readFd: Int32, writeFd: Int32) {
    var fds: (Int32, Int32) = (-1, -1)
    let opened = withUnsafeMutablePointer(to: &fds) { ptr in
        ptr.withMemoryRebound(to: Int32.self, capacity: 2) { Darwin.pipe($0) }
    }
    guard opened == 0 else { return (-1, -1) }
    for fd in [fds.0, fds.1] {
        let flags = fcntl(fd, F_GETFL, 0)
        if flags >= 0 {
            _ = fcntl(fd, F_SETFL, flags | O_NONBLOCK)
        }
        _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
    }
    return (fds.0, fds.1)
}

/// An object retained once and packed into a word.
private func retainedBits(_ value: some AnyObject) -> Int64 {
    Int64(Int(bitPattern: Unmanaged.passRetained(value).toOpaque()))
}

/// Releases the object a word holds; zero holds none.
private func releaseObject<Value: AnyObject>(_ bits: Int64, as _: Value.Type) {
    guard let raw = UnsafeRawPointer(bitPattern: Int(bits)) else { return }
    Unmanaged<Value>.fromOpaque(raw).release()
}
