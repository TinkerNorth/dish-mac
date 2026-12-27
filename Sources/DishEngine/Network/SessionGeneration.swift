// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import CryptoKit
import Darwin
import DishCore
import Foundation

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
