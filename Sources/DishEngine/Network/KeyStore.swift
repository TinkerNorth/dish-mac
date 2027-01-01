// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.
//
// Pairing-key and TOFU cert-pin storage seam (PLAN D3 / gap G17). The 32-byte
// pairing key is the long-lived trust root of the whole protocol, and TOFU TLS
// certificate pins anchor host identity — neither belongs in UserDefaults
// (world-readable plist on disk). Production uses the macOS Keychain; tests
// and headless CI inject the in-memory implementation. `ConnectionStore` owns
// the one-time UserDefaults → KeyStore migration.

import Foundation
import os
import Security

/// Storage for per-satellite pairing keys (64-char hex, keyed by stable
/// satellite id `mid:<machineId>` / legacy `wifi:<ip>:<port>`) and TOFU TLS
/// certificate fingerprints (SHA-256 hex, keyed by host or `moonlight:<addr>`).
///
/// Implementations must be safe to call from any thread: the manager reads
/// pairing keys through `PairingKeyReader`'s queue, TLS delegates verify cert
/// pins on `URLSession` / `NWConnection` queues, the store writes on the main
/// actor, and tests call from XCTest queues.
/// Result of a backing Keychain/KeyStore read so callers can distinguish
/// confirmed absence (`errSecItemNotFound`, safe to negative-cache) from
/// transient failures (e.g. `errSecInteractionNotAllowed`, must NOT cache).
enum KeyStoreReadResult: Equatable, Sendable {
    case found(String)
    case notFound
    case transientError

    var value: String? {
        switch self {
        case let .found(hex): hex
        case .notFound, .transientError: nil
        }
    }
}

protocol KeyStore: Sendable {
    /// The stored key, or nil when absent (or unreadable).
    func pairingKeyHex(for id: String) -> String?
    /// Persist (insert or replace) a key. Returns false when the backing
    /// store refused the write — callers that DELETE a fallback copy must
    /// only do so on success.
    @discardableResult
    func setPairingKeyHex(_ keyHex: String, for id: String) -> Bool
    /// Drop a key. Returns false when the backing store kept it; an absent key is not kept.
    @discardableResult
    func removePairingKey(for id: String) -> Bool

    /// The stored TOFU TLS certificate fingerprint (SHA-256 hex), or nil when
    /// absent (or unreadable).
    func certPin(for host: String) -> String?
    /// Typed cert-pin read distinguishing confirmed absence from transient IPC errors.
    func certPinResult(for host: String) -> KeyStoreReadResult
    /// Persist (insert or replace) a TOFU cert pin. Returns false when the
    /// backing store refused the write — callers that DELETE a fallback copy
    /// must only do so on success.
    @discardableResult
    func setCertPin(_ fingerprintHex: String, for host: String) -> Bool
    /// Drop a TOFU cert pin. Removing an absent pin is a no-op.
    func removeCertPin(for host: String)
}

extension KeyStore {
    func certPinResult(for host: String) -> KeyStoreReadResult {
        certPin(for: host).map(KeyStoreReadResult.found) ?? .notFound
    }
}

/// Keychain-backed production store: one `kSecClassGenericPassword` item per
/// satellite key or host pin, service-scoped so the items are recognizably ours
/// in Keychain Access. Uses the login keychain (no data-protection flag): the
/// app is not sandboxed/entitled. An item's access list names the builds that
/// may read it by code hash, so any other build's read waits on macOS's prompt.
final class KeychainKeyStore: KeyStore {

    /// `kSecAttrService` value for per-satellite pairing keys.
    static let service = "com.tinkernorth.dish.pairing-key"
    /// `kSecAttrService` value for TOFU TLS certificate pins.
    static let certPinService = "com.tinkernorth.dish.cert-pin"
    /// Account prefix left behind when macOS refuses delete (`errSecInvalidOwnerEdit`)
    /// and Dish overwrites the item with a blank placeholder.
    static let erasedAccountPrefix = "erased:"

    /// Filters out empty accounts and `"erased:"` tombstones so `InstallIdentity`
    /// never loops trying to re-delete already-erased items (`#158`).
    static func livePairingKeyIds(fromAccounts accounts: [String]) -> [String] {
        accounts.filter { !$0.isEmpty && !$0.hasPrefix(erasedAccountPrefix) }
    }

    private static let log = Logger(subsystem: "com.tinkernorth.dish", category: "keystore")

    private let keychain: UncheckedTransfer<SecKeychain?>

    /// `keychain` nil means the user's own keychains, as the app uses; a test hands in a throwaway file keychain.
    init(keychain: SecKeychain?) {
        self.keychain = UncheckedTransfer(value: keychain)
    }

    func pairingKeyHex(for id: String) -> String? {
        readValue(service: Self.service, account: id)
    }

    @discardableResult
    func setPairingKeyHex(_ keyHex: String, for id: String) -> Bool {
        writeValue(keyHex, service: Self.service, account: id)
    }

    @discardableResult
    func removePairingKey(for id: String) -> Bool {
        removeValue(service: Self.service, account: id)
    }

    /// The ids a key is stored under, a satellite's that is no longer remembered included;
    /// nil when the keychain does not say.
    func pairingKeyIds() -> [String]? {
        var query = searchQuery(service: Self.service, account: nil)
        query[kSecReturnAttributes as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitAll
        var found: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &found)
        if status == errSecItemNotFound {
            return []
        }
        guard status == errSecSuccess, let items = found as? [[String: Any]] else {
            Self.log.error("keychain list failed (\(status, privacy: .public))")
            return nil
        }
        return Self.livePairingKeyIds(fromAccounts: items.compactMap { $0[kSecAttrAccount as String] as? String })
    }

    func certPin(for host: String) -> String? {
        certPinResult(for: host).value
    }

    func certPinResult(for host: String) -> KeyStoreReadResult {
        readResult(service: Self.certPinService, account: host)
    }

    @discardableResult
    func setCertPin(_ fingerprintHex: String, for host: String) -> Bool {
        guard !fingerprintHex.isEmpty else {
            removeValue(service: Self.certPinService, account: host)
            return true
        }
        return writeValue(fingerprintHex, service: Self.certPinService, account: host)
    }

    func removeCertPin(for host: String) {
        removeValue(service: Self.certPinService, account: host)
    }

    private func readValue(service: String, account: String) -> String? {
        readResult(service: service, account: account).value
    }

    private func readResult(service: String, account: String) -> KeyStoreReadResult {
        var query = searchQuery(service: service, account: account)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        if status == errSecItemNotFound {
            return .notFound
        }
        guard status == errSecSuccess else {
            Self.log.error("keychain read failed (\(status, privacy: .public))")
            return .transientError
        }
        guard let data = item as? Data, let value = String(data: data, encoding: .utf8), !value.isEmpty else { return .notFound }
        return .found(value)
    }

    @discardableResult
    private func writeValue(_ value: String, service: String, account: String) -> Bool {
        let payload = Data(value.utf8)
        var add = itemQuery(service: service, account: account)
        add[kSecUseKeychain as String] = keychain.value
        add[kSecValueData as String] = payload
        var status = SecItemAdd(add as CFDictionary, nil)
        if status == errSecDuplicateItem {
            status = SecItemUpdate(
                searchQuery(service: service, account: account) as CFDictionary,
                [kSecValueData as String: payload] as CFDictionary
            )
        }
        if status != errSecSuccess {
            Self.log.error("keychain write failed (\(status, privacy: .public))")
        }
        return status == errSecSuccess
    }

    /// macOS lets an app delete only a password saved under the app's own name ("Dish 2.app" may
    /// not delete what "Dish.app" saved) but change any: the secret goes, and what is left moves
    /// aside for a key of this app's own, which it reads without a prompt.
    @discardableResult
    private func removeValue(service: String, account: String) -> Bool {
        let query = searchQuery(service: service, account: account) as CFDictionary
        var status = SecItemDelete(query)
        if status == errSecInvalidOwnerEdit {
            let emptied: [CFString: Any] = [
                kSecValueData: Data("-".utf8),
                kSecAttrAccount: "\(Self.erasedAccountPrefix)\(UUID().uuidString)"
            ]
            status = SecItemUpdate(query, emptied as CFDictionary)
        }
        let gone = status == errSecSuccess || status == errSecItemNotFound
        if !gone {
            Self.log.error("keychain delete failed (\(status, privacy: .public))")
        }
        return gone
    }

    private func itemQuery(service: String, account: String?) -> [String: Any] {
        var query: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service]
        query[kSecAttrAccount as String] = account
        return query
    }

    private func searchQuery(service: String, account: String?) -> [String: Any] {
        var query = itemQuery(service: service, account: account)
        query[kSecMatchSearchList as String] = keychain.value.map { [$0] }
        return query
    }
}

/// KeyStore wrapper used when `InstallIdentity.settle()` returns `.mixed`:
/// blocks reading or mixing Satellite pairing keys from another Mac while still
/// allowing TOFU host cert pin reads/writes and key removals (`#158`).
final class MixedStandingKeyStore: KeyStore, Sendable {
    private let backing: KeyStore

    init(wrapping backing: KeyStore) {
        self.backing = backing
    }

    func pairingKeyHex(for _: String) -> String? {
        nil
    }

    @discardableResult
    func setPairingKeyHex(_: String, for _: String) -> Bool {
        false
    }

    @discardableResult
    func removePairingKey(for id: String) -> Bool {
        backing.removePairingKey(for: id)
    }

    func certPin(for host: String) -> String? {
        backing.certPin(for: host)
    }

    func certPinResult(for host: String) -> KeyStoreReadResult {
        backing.certPinResult(for: host)
    }

    @discardableResult
    func setCertPin(_ fingerprintHex: String, for host: String) -> Bool {
        backing.setCertPin(fingerprintHex, for: host)
    }

    func removeCertPin(for host: String) {
        backing.removeCertPin(for: host)
    }
}

/// In-memory store for tests and headless CI (PLAN D3): same contract, no
/// Keychain dependency, thread-safe.
final class InMemoryKeyStore: KeyStore, Sendable {
    private struct Storage: Sendable {
        var pairingKeys: [String: String] = [:]
        var certPins: [String: String] = [:]
    }

    private let box = TrackedLock(Storage(), "keystore.memory")

    func pairingKeyHex(for id: String) -> String? {
        box.withLock { $0.pairingKeys[id] }
    }

    @discardableResult
    func setPairingKeyHex(_ keyHex: String, for id: String) -> Bool {
        box.withLock { $0.pairingKeys[id] = keyHex }
        return true
    }

    @discardableResult
    func removePairingKey(for id: String) -> Bool {
        box.withLock { _ = $0.pairingKeys.removeValue(forKey: id) }
        return true
    }

    func certPin(for host: String) -> String? {
        box.withLock { $0.certPins[host] }
    }

    @discardableResult
    func setCertPin(_ fingerprintHex: String, for host: String) -> Bool {
        box.withLock { storage in
            if fingerprintHex.isEmpty {
                storage.certPins.removeValue(forKey: host)
            } else {
                storage.certPins[host] = fingerprintHex
            }
        }
        return true
    }

    func removeCertPin(for host: String) {
        box.withLock { _ = $0.certPins.removeValue(forKey: host) }
    }
}
