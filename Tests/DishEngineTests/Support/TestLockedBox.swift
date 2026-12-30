// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import os

/// Test-only synchronized box for non-`Sendable` test doubles and recording fixtures.
final class TestLockedBox<Value>: @unchecked Sendable {
    private let lock: OSAllocatedUnfairLock<Value>

    init(_ initial: Value, name _: StaticString = "test.lockedBox") {
        lock = OSAllocatedUnfairLock(uncheckedState: initial)
    }

    func get() -> Value {
        lock.withLockUnchecked { $0 }
    }

    func set(_ newValue: Value) {
        lock.withLockUnchecked { $0 = newValue }
    }

    func mutate<T>(_ body: (inout Value) -> T) -> T {
        lock.withLockUnchecked(body)
    }
}
