// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import CryptoKit
import Darwin
import DishAtomics
import DishCore
import Foundation

/// The satellite session's send gate: a priority-inheriting Darwin unfair lock
/// one sender holds from claiming its counter to its non-blocking `sendto`,
/// upholding the satellite's strict monotonic counter-order rule without a
/// userspace `sched_yield()` spinlock. A re-key and a socket change hold it
/// too so no send seals under a retiring key or writes to a closing fd.
final class SendGate: @unchecked Sendable {
    private let unfairLock = UnsafeMutablePointer<os_unfair_lock_s>.allocate(capacity: 1)
    private let held = UnsafeMutablePointer<Int32>.allocate(capacity: 1)

    init() {
        unfairLock.initialize(to: os_unfair_lock_s())
        held.initialize(to: 0)
    }

    deinit {
        unfairLock.deinitialize(count: 1)
        unfairLock.deallocate()
        held.deinitialize(count: 1)
        held.deallocate()
    }

    func take() {
        os_unfair_lock_lock(unfairLock)
        dish_atomic_store_i32(held, 1)
    }

    func release() {
        dish_atomic_store_i32(held, 0)
        os_unfair_lock_unlock(unfairLock)
    }

    /// Whether a sender holds it now; a snapshot, for the tests.
    var isTaken: Bool {
        dish_atomic_load_relaxed_i32(held) != 0
    }

    func hold<T>(_ body: () throws -> T) rethrows -> T {
        take()
        defer { release() }
        return try body()
    }
}

/// The key and token one session PUT installed, as one object, so a re-key
/// swaps both at once.
final class SessionGeneration: Sendable {
    /// Before any PUT, while the socket is closed: nothing is sent under it.
    static let unkeyed = SessionGeneration(key: SymmetricKey(data: Data(count: ProtocolConstants.cryptoKeySize)), token: 0)

    let key: SymmetricKey
    let token: UInt32

    init(key: SymmetricKey, token: UInt32) {
        self.key = key
        self.token = token
    }
}

/// `sendto`'s shape, so a test can stand in for the socket.
typealias SocketSend = (
    _ fd: Int32,
    _ bytes: UnsafeRawPointer?,
    _ count: Int,
    _ flags: Int32,
    _ address: UnsafePointer<sockaddr>?,
    _ addressLength: socklen_t
) -> Int

extension SatelliteClient {
    /// The socket's own `sendto`.
    static func systemSend(
        _ fd: Int32,
        _ bytes: UnsafeRawPointer?,
        _ count: Int,
        _ flags: Int32,
        _ address: UnsafePointer<sockaddr>?,
        _ addressLength: socklen_t
    ) -> Int {
        Darwin.sendto(fd, bytes, count, flags, address, addressLength)
    }
}
