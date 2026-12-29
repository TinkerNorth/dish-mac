// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Foundation
@testable import DishEngine

/// The gateway's pin registry in memory, for the suites that run it against a
/// loopback host.
final class MemoryPins: MoonlightPinRegistry {
    private let storage = TestLockedBox<[String: String]>([:])

    func certPin(host: String) -> String? {
        storage.get()[host]
    }

    func setCertPin(host: String, fingerprintHex: String) {
        storage.mutate { $0[host] = fingerprintHex }
    }

    func forgetCertPin(host: String) {
        storage.mutate { _ = $0.removeValue(forKey: host) }
    }
}
