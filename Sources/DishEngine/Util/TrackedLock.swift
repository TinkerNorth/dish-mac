// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Foundation
import os

/// A lock with a stable name, `area.thing`, backed by a fixed-address
/// heap-allocated `OSAllocatedUnfairLock` (or `NSLock`) so `os_unfair_lock_s`
/// is never stored by value in a Swift struct or mutated through `mutating`
/// exclusivity accessors. The plain build holds only the backing lock; a
/// LOCK_STATS build also counts, per thread role, each acquisition, its wait
/// and hold, the locks it nests inside and the blocking calls made while held.
final class TrackedLock: Sendable {
    private enum Backing: Sendable {
        case unfair(OSAllocatedUnfairLock<Void>)
        case mutex(NSLock)

        func lock() {
            switch self {
            case let .unfair(unfair): unfair.lock()
            case let .mutex(mutex): mutex.lock()
            }
        }

        func unlock() {
            switch self {
            case let .unfair(unfair): unfair.unlock()
            case let .mutex(mutex): mutex.unlock()
            }
        }

        func lockIfFree() -> Bool {
            switch self {
            case let .unfair(unfair): unfair.lockIfAvailable()
            case let .mutex(mutex): mutex.try()
            }
        }
    }

    private let backing: Backing
    #if LOCK_STATS
    private let id: Int
    #endif

    init(_ name: StaticString) {
        backing = .unfair(OSAllocatedUnfairLock())
        #if LOCK_STATS
        id = lockStatsLockId(name)
        #endif
    }

    init(_: os_unfair_lock_s, _ name: StaticString) {
        backing = .unfair(OSAllocatedUnfairLock())
        #if LOCK_STATS
        id = lockStatsLockId(name)
        #endif
    }

    init(_ primitive: NSLock, _ name: StaticString) {
        backing = .mutex(primitive)
        #if LOCK_STATS
        id = lockStatsLockId(name)
        #endif
    }

    #if LOCK_STATS
    func lock() {
        let thread = LockThreadState.current()
        let role = thread.noteAttempt(id)
        let requestedNs = lockStatsNow()
        let contended = !backing.lockIfFree()
        if contended {
            backing.lock()
        }
        thread.noteAcquired(id, role: role, requestedNs: requestedNs, contended: contended)
    }

    func unlock() {
        let thread = LockThreadState.current()
        let release = thread.takeHeld(id)
        backing.unlock()
        thread.record(release)
    }
    #else
    func lock() {
        backing.lock()
    }

    func unlock() {
        backing.unlock()
    }
    #endif

    func withLock<T>(_ body: () throws -> T) rethrows -> T {
        lock()
        defer { unlock() }
        return try body()
    }
}
