// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Darwin
import Foundation
@testable import DishEngine

/// Thread-scoped Darwin `malloc_logger` counter serialized across hot-path
/// allocation tests.
enum MallocProbe {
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
            return -1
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
