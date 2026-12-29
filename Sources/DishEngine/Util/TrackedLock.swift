// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import os

/// A lock with a stable name, `area.thing`, over the value it guards, backed by
/// a fixed-address heap-allocated `OSAllocatedUnfairLock<Value>` (macOS 13+).
/// The plain build holds only the backing lock; a `LOCK_STATS` build also
/// counts, per thread role, each acquisition, its wait and hold, the locks it
/// nests inside, and the blocking calls made while held.
package final class TrackedLock<Value: Sendable>: Sendable {
    private let backing: OSAllocatedUnfairLock<Value>
    #if LOCK_STATS
    private let id: Int
    #endif

    package init(_ initial: Value, _ name: StaticString) {
        backing = OSAllocatedUnfairLock(initialState: initial)
        #if LOCK_STATS
        id = lockStatsLockId(name)
        #endif
    }

    #if LOCK_STATS
    /// Runs `body` with the guarded value under the lock, counted on this thread.
    package func withLock<Result>(_ body: (inout Value) throws -> Result) rethrows -> Result {
        let thread = LockThreadState.current()
        let role = thread.noteAttempt(id)
        let requestedNs = lockStatsNow()
        var release: LockThreadState.Release?
        defer { thread.record(release) }
        if let attempt = try backing.withLockIfAvailableUnchecked({ state -> Result in
            thread.noteAcquired(id, role: role, requestedNs: requestedNs, contended: false)
            defer { release = thread.takeHeld(id) }
            return try body(&state)
        }) {
            return attempt
        }
        return try backing.withLockUnchecked { state -> Result in
            thread.noteAcquired(id, role: role, requestedNs: requestedNs, contended: true)
            defer { release = thread.takeHeld(id) }
            return try body(&state)
        }
    }
    #else
    /// Runs `body` with the guarded value under the lock.
    package func withLock<Result>(_ body: (inout Value) throws -> Result) rethrows -> Result {
        try backing.withLockUnchecked(body)
    }
    #endif
}

extension TrackedLock where Value == Void {
    package convenience init(_ name: StaticString) {
        self.init((), name)
    }

    package func withLock<Result>(_ body: () throws -> Result) rethrows -> Result {
        try withLock { (_: inout Void) in try body() }
    }
}
