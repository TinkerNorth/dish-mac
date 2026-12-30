// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore

/// Thread-safe TOFU cert pin vault backed by `KeyStore` with an in-memory
/// write-through cache, shared across TLS delegate queues and the main actor.
/// Blocking Keychain IPC always runs outside the cache lock; transient
/// Keychain errors are never negative-cached.
final class CertPinVault: MoonlightPinRegistry, Sendable {
    private enum CachedPin: Sendable {
        case absent
        case pinned(String)

        var value: String? {
            switch self {
            case .absent: nil
            case let .pinned(hex): hex
            }
        }
    }

    private struct CacheState: Sendable {
        var pins: [String: CachedPin] = [:]
        var generation: UInt64 = 0
    }

    private let keyStore: KeyStore
    private let cache = TrackedLock(CacheState(), "keystore.certPins")

    init(keyStore: KeyStore) {
        self.keyStore = keyStore
    }

    func certPin(host: String) -> String? {
        let (cached, generation) = cache.withLock { state -> (CachedPin?, UInt64) in
            (state.pins[host], state.generation)
        }
        if let cached {
            return cached.value
        }
        let result = keyStore.certPinResult(for: host)
        switch result {
        case let .found(hex):
            cache.withLock { state in
                if state.generation == generation {
                    state.pins[host] = .pinned(hex)
                }
            }
            return hex
        case .notFound:
            cache.withLock { state in
                if state.generation == generation {
                    state.pins[host] = .absent
                }
            }
            return nil
        case .transientError:
            return nil
        }
    }

    func setCertPin(host: String, fingerprintHex: String) {
        _ = writeCertPin(host: host, fingerprintHex: fingerprintHex)
    }

    @discardableResult
    func writeCertPin(host: String, fingerprintHex: String) -> Bool {
        if fingerprintHex.isEmpty {
            keyStore.removeCertPin(for: host)
            cache.withLock { state in
                state.generation &+= 1
                state.pins[host] = .absent
            }
            return true
        }
        let ok = keyStore.setCertPin(fingerprintHex, for: host)
        if ok {
            cache.withLock { state in
                state.generation &+= 1
                state.pins[host] = .pinned(fingerprintHex)
            }
        }
        return ok
    }

    func forgetCertPin(host: String) {
        keyStore.removeCertPin(for: host)
        cache.withLock { state in
            state.generation &+= 1
            state.pins[host] = .absent
        }
    }
}
