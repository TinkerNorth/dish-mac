// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.
//
// G17: pairing keys and TOFU cert pins live behind the KeyStore seam —
// Keychain in production, in-memory for tests/CI — with a one-time migration
// out of UserDefaults.

import DishTestSupport
import Security
import XCTest
@testable import DishEngine

final class KeyStoreTests: XCTestCase {

    // MARK: - InMemoryKeyStore contract

    func testInMemoryRoundTrip() {
        let store = InMemoryKeyStore()
        XCTAssertNil(store.pairingKeyHex(for: "mid:a"))
        XCTAssertTrue(store.setPairingKeyHex("aa11", for: "mid:a"))
        XCTAssertEqual(store.pairingKeyHex(for: "mid:a"), "aa11")
        store.setPairingKeyHex("bb22", for: "mid:a")
        XCTAssertEqual(store.pairingKeyHex(for: "mid:a"), "bb22")
        store.removePairingKey(for: "mid:a")
        XCTAssertNil(store.pairingKeyHex(for: "mid:a"))
        // Removing an absent key is a no-op, not a crash.
        store.removePairingKey(for: "mid:a")
    }

    func testInMemoryKeysAreIsolatedPerId() {
        let store = InMemoryKeyStore()
        store.setPairingKeyHex("aa", for: "mid:a")
        store.setPairingKeyHex("bb", for: "wifi:1.2.3.4:9876")
        XCTAssertEqual(store.pairingKeyHex(for: "mid:a"), "aa")
        XCTAssertEqual(store.pairingKeyHex(for: "wifi:1.2.3.4:9876"), "bb")
        store.removePairingKey(for: "mid:a")
        XCTAssertEqual(store.pairingKeyHex(for: "wifi:1.2.3.4:9876"), "bb")
    }

    func testInMemoryCertPinRoundTripAndIsolationFromPairingKeys() {
        let store = InMemoryKeyStore()
        XCTAssertNil(store.certPin(for: "10.0.0.1"))
        XCTAssertTrue(store.setCertPin("pin-1", for: "10.0.0.1"))
        XCTAssertTrue(store.setCertPin("pin-2", for: "moonlight:10.0.0.1"))
        XCTAssertTrue(store.setPairingKeyHex("key-1", for: "10.0.0.1"))
        XCTAssertEqual(store.certPin(for: "10.0.0.1"), "pin-1")
        XCTAssertEqual(store.certPin(for: "moonlight:10.0.0.1"), "pin-2")
        XCTAssertEqual(store.pairingKeyHex(for: "10.0.0.1"), "key-1")

        // Overwrite and empty-string normalization.
        XCTAssertTrue(store.setCertPin("pin-1-updated", for: "10.0.0.1"))
        XCTAssertEqual(store.certPin(for: "10.0.0.1"), "pin-1-updated")
        XCTAssertTrue(store.setCertPin("", for: "10.0.0.1"))
        XCTAssertNil(store.certPin(for: "10.0.0.1"))
        XCTAssertEqual(store.pairingKeyHex(for: "10.0.0.1"), "key-1")

        store.removeCertPin(for: "moonlight:10.0.0.1")
        XCTAssertNil(store.certPin(for: "moonlight:10.0.0.1"))
        store.removeCertPin(for: "moonlight:10.0.0.1")
    }

    // MARK: - KeychainKeyStore, in a keychain file of the test's own

    private func makeKeychain(at path: String = FakeSatelliteThrowawayKeychain.freshPath()) throws -> SecKeychain {
        guard let keychain = FakeSatelliteThrowawayKeychain.another(at: path) else { throw XCTSkip("no throwaway keychain on this runner") }
        return keychain
    }

    func testKeychainRoundTrip() throws {
        let store = try KeychainKeyStore(keychain: makeKeychain())
        XCTAssertTrue(store.setPairingKeyHex("cafe01", for: "mid:a"))
        XCTAssertEqual(store.pairingKeyHex(for: "mid:a"), "cafe01")
        // Second write must replace, not duplicate.
        XCTAssertTrue(store.setPairingKeyHex("cafe02", for: "mid:a"))
        XCTAssertEqual(store.pairingKeyHex(for: "mid:a"), "cafe02")
        store.removePairingKey(for: "mid:a")
        XCTAssertNil(store.pairingKeyHex(for: "mid:a"))
    }

    func testKeychainCertPinRoundTripAndServiceIsolation() throws {
        let store = try KeychainKeyStore(keychain: makeKeychain())
        let account = "10.0.0.1"
        XCTAssertTrue(store.setCertPin("pin-cafe01", for: account))
        XCTAssertEqual(store.certPin(for: account), "pin-cafe01")
        XCTAssertNil(store.pairingKeyHex(for: account), "cert pin service must stay isolated from pairing keys")

        XCTAssertTrue(store.setPairingKeyHex("key-beef01", for: account))
        XCTAssertTrue(store.setCertPin("pin-cafe02", for: account))
        XCTAssertEqual(store.certPin(for: account), "pin-cafe02")
        XCTAssertEqual(store.pairingKeyHex(for: account), "key-beef01")

        store.removeCertPin(for: account)
        XCTAssertNil(store.certPin(for: account))
        XCTAssertEqual(store.pairingKeyHex(for: account), "key-beef01")
    }

    func testEveryPairingKeyIsListedAndRemovedAndThePinsStay() throws {
        let store = try KeychainKeyStore(keychain: makeKeychain())
        let ids = ["mid:a", "mid:b", "wifi:10.0.0.1:9876"]
        for id in ids {
            XCTAssertTrue(store.setPairingKeyHex("cafe01", for: id))
        }
        XCTAssertTrue(store.setCertPin("pin-cafe01", for: "10.0.0.1"))
        XCTAssertEqual(store.pairingKeyIds()?.sorted(), ids)
        XCTAssertEqual(ids.map(store.removePairingKey), [true, true, true])
        XCTAssertEqual(store.pairingKeyIds(), [])
        XCTAssertEqual(ids.compactMap(store.pairingKeyHex), [])
        XCTAssertEqual(store.certPin(for: "10.0.0.1"), "pin-cafe01")
        XCTAssertTrue(store.removePairingKey(for: ids[0]), "a key that is not there is not kept")
    }

    func testAKeyTheKeychainKeepsIsSaidToBeKeptAndGoesTheNextTime() throws {
        let path = FakeSatelliteThrowawayKeychain.freshPath()
        let store = try KeychainKeyStore(keychain: makeKeychain(at: path))
        XCTAssertTrue(store.setPairingKeyHex("cafe01", for: "mid:a"))
        try FakeSatelliteThrowawayKeychain.shut(at: path) {
            XCTAssertFalse(store.removePairingKey(for: "mid:a"))
        }
        XCTAssertEqual(store.pairingKeyIds(), ["mid:a"])
        XCTAssertTrue(store.removePairingKey(for: "mid:a"))
        XCTAssertEqual(store.pairingKeyIds(), [])
    }

    /// The `security` tool saves this key, so macOS counts it as another app's: a copy of Dish under
    /// another name is refused the same way.
    func testAKeyThisAppMayNotDeleteLosesItsValueAndMakesRoomForItsOwn() throws {
        let path = FakeSatelliteThrowawayKeychain.freshPath()
        let store = try KeychainKeyStore(keychain: makeKeychain(at: path))
        let key = String(repeating: "1f", count: 32)
        let item = ["-s", KeychainKeyStore.service]
        XCTAssertNotNil(try securityTool(["add-generic-password", "-a", "mid:a"] + item + ["-w", key, path]))
        XCTAssertTrue(store.removePairingKey(for: "mid:a"))
        // Whoever overwrites an item is the one who may read it: hand it back to the tool.
        let phrase = FakeSatelliteThrowawayKeychain.phrase
        XCTAssertNotNil(try securityTool(["set-generic-password-partition-list", "-S", "apple-tool:,apple:"] + item + ["-k", phrase, path]))
        let left = try XCTUnwrap(securityTool(["find-generic-password"] + item + ["-w", path]))
        XCTAssertNotEqual(left, key)

        XCTAssertTrue(store.setPairingKeyHex("cafe01", for: "mid:a"))
        XCTAssertEqual(withoutAPrompt { store.pairingKeyHex(for: "mid:a") }, "cafe01")
    }

    // MARK: - UserDefaults → KeyStore migration (ConnectionStore.init)

    func testLegacyDefaultsKeysMigrateIntoKeyStore() {
        let defaults = makeDefaults()
        defaults.set("11aa", forKey: "wifi_shared_key:wifi:1.2.3.4:9876")
        defaults.set("22bb", forKey: "wifi_shared_key:mid:m-1")

        let keyStore = InMemoryKeyStore()
        let store = ConnectionStore(defaults: defaults, keyStore: keyStore)

        XCTAssertEqual(store.sharedKey(for: "wifi:1.2.3.4:9876"), "11aa")
        XCTAssertEqual(store.sharedKey(for: "mid:m-1"), "22bb")
        // The plaintext copies are gone from defaults.
        XCTAssertNil(defaults.string(forKey: "wifi_shared_key:wifi:1.2.3.4:9876"))
        XCTAssertNil(defaults.string(forKey: "wifi_shared_key:mid:m-1"))
    }

    func testMigrationNeverDowngradesExistingKeyStoreEntry() {
        let defaults = makeDefaults()
        defaults.set("stale-old", forKey: "wifi_shared_key:mid:m-2")

        let keyStore = InMemoryKeyStore()
        keyStore.setPairingKeyHex("fresh-new", for: "mid:m-2")
        let store = ConnectionStore(defaults: defaults, keyStore: keyStore)

        XCTAssertEqual(store.sharedKey(for: "mid:m-2"), "fresh-new")
        // The legacy copy is still cleaned up (the KeyStore already had a key).
        XCTAssertNil(defaults.string(forKey: "wifi_shared_key:mid:m-2"))
    }

    func testMigrationIsIdempotentAcrossRelaunches() {
        let defaults = makeDefaults()
        defaults.set("11aa", forKey: "wifi_shared_key:mid:m-3")

        let keyStore = InMemoryKeyStore()
        _ = ConnectionStore(defaults: defaults, keyStore: keyStore)
        // Second launch over the same defaults+keystore: nothing to migrate,
        // nothing lost.
        let second = ConnectionStore(defaults: defaults, keyStore: keyStore)
        XCTAssertEqual(second.sharedKey(for: "mid:m-3"), "11aa")
    }

    /// A refused KeyStore write must NOT delete the only copy of the key.
    func testMigrationKeepsDefaultsCopyWhenKeyStoreRefuses() {
        let defaults = makeDefaults()
        defaults.set("11aa", forKey: "wifi_shared_key:mid:m-4")

        _ = ConnectionStore(defaults: defaults, keyStore: RefusingKeyStore())
        XCTAssertEqual(defaults.string(forKey: "wifi_shared_key:mid:m-4"), "11aa")
    }

    // MARK: - UserDefaults → KeyStore cert pin migration (ConnectionStore.init)

    func testLegacyDefaultsCertPinsMigrateIntoKeyStore() {
        let defaults = makeDefaults()
        defaults.set("aabbcc", forKey: "cert_pin:10.0.0.1")
        defaults.set("ddeeff", forKey: "cert_pin:moonlight:10.0.0.2")

        let keyStore = InMemoryKeyStore()
        let store = ConnectionStore(defaults: defaults, keyStore: keyStore)

        XCTAssertEqual(store.certPin(host: "10.0.0.1"), "aabbcc")
        XCTAssertEqual(store.certPin(host: "moonlight:10.0.0.2"), "ddeeff")
        XCTAssertEqual(keyStore.certPin(for: "10.0.0.1"), "aabbcc")
        XCTAssertEqual(keyStore.certPin(for: "moonlight:10.0.0.2"), "ddeeff")
        XCTAssertNil(defaults.object(forKey: "cert_pin:10.0.0.1"))
        XCTAssertNil(defaults.object(forKey: "cert_pin:moonlight:10.0.0.2"))
    }

    func testCertPinMigrationNeverDowngradesExistingKeyStoreEntry() {
        let defaults = makeDefaults()
        defaults.set("stale-pin", forKey: "cert_pin:10.0.0.2")

        let keyStore = InMemoryKeyStore()
        keyStore.setCertPin("fresh-pin", for: "10.0.0.2")
        let store = ConnectionStore(defaults: defaults, keyStore: keyStore)

        XCTAssertEqual(store.certPin(host: "10.0.0.2"), "fresh-pin")
        XCTAssertNil(defaults.object(forKey: "cert_pin:10.0.0.2"))
    }

    func testCertPinMigrationDropsEmptyOrInvalidLegacyEntries() {
        let defaults = makeDefaults()
        defaults.set("", forKey: "cert_pin:10.0.0.3")
        defaults.set(42, forKey: "cert_pin:10.0.0.4")
        defaults.set("orphan", forKey: "cert_pin:")

        let keyStore = InMemoryKeyStore()
        let store = ConnectionStore(defaults: defaults, keyStore: keyStore)

        XCTAssertNil(store.certPin(host: "10.0.0.3"))
        XCTAssertNil(store.certPin(host: "10.0.0.4"))
        XCTAssertNil(store.certPin(host: ""))
        XCTAssertNil(defaults.object(forKey: "cert_pin:10.0.0.3"))
        XCTAssertNil(defaults.object(forKey: "cert_pin:10.0.0.4"))
        XCTAssertNil(defaults.object(forKey: "cert_pin:"))
    }

    func testCertPinMigrationIsIdempotentAcrossRelaunches() {
        let defaults = makeDefaults()
        defaults.set("112233", forKey: "cert_pin:10.0.0.5")

        let keyStore = InMemoryKeyStore()
        _ = ConnectionStore(defaults: defaults, keyStore: keyStore)
        let second = ConnectionStore(defaults: defaults, keyStore: keyStore)

        XCTAssertEqual(second.certPin(host: "10.0.0.5"), "112233")
        XCTAssertNil(defaults.object(forKey: "cert_pin:10.0.0.5"))
    }

    func testCertPinMigrationKeepsDefaultsCopyWhenKeyStoreRefuses() {
        let defaults = makeDefaults()
        defaults.set("445566", forKey: "cert_pin:10.0.0.6")

        _ = ConnectionStore(defaults: defaults, keyStore: RefusingKeyStore())
        XCTAssertEqual(defaults.string(forKey: "cert_pin:10.0.0.6"), "445566")
    }

    func testErasedTombstoneAccountsAreSkippedByLivePairingKeyFilter() {
        let accounts = ["mid:a", "erased:0000-1111", "", "wifi:10.0.0.1:9876", "erased:2222-3333"]
        XCTAssertEqual(
            KeychainKeyStore.livePairingKeyIds(fromAccounts: accounts),
            ["mid:a", "wifi:10.0.0.1:9876"],
            "#158: erased: tombstones must never be returned as live pairing keys"
        )
    }

    func testMixedStandingKeyStoreBlocksPairingKeyReadsWhilePreservingCertPins() {
        let backing = InMemoryKeyStore()
        backing.setPairingKeyHex("deadbeef", for: "mid:copied")
        backing.setCertPin("pin-1234", for: "10.0.0.5")

        let mixed = MixedStandingKeyStore(wrapping: backing)
        XCTAssertNil(mixed.pairingKeyHex(for: "mid:copied"), ".mixed standing must never expose kept Satellite keys")
        XCTAssertFalse(mixed.setPairingKeyHex("cafe", for: "mid:new"), ".mixed standing must refuse writing new keys")
        XCTAssertEqual(mixed.certPin(for: "10.0.0.5"), "pin-1234", "TOFU host pins remain readable")
        XCTAssertEqual(mixed.certPinResult(for: "10.0.0.5"), .found("pin-1234"))
        XCTAssertTrue(mixed.removePairingKey(for: "mid:copied"))
        XCTAssertNil(backing.pairingKeyHex(for: "mid:copied"))
    }
}

private extension XCTestCase {

    private static var promptSeconds: TimeInterval {
        20
    }

    /// What macOS's `security` tool printed; nil when it failed, or waited on a prompt nobody answers.
    func securityTool(_ arguments: [String]) throws -> String? {
        let process = Process()
        let output = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/security")
        process.arguments = arguments
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        let ended = expectation(description: "security \(arguments[0])")
        process.terminationHandler = { _ in ended.fulfill() }
        try process.run()
        wait(for: [ended], timeout: Self.promptSeconds)
        guard !process.isRunning else {
            process.terminate()
            return nil
        }
        let printed = output.fileHandleForReading.readDataToEndOfFile()
        return process.terminationStatus == 0 ? String(bytes: printed.dropLast(), encoding: .utf8) : nil
    }

    /// What `body` answered. A prompt nobody answers ends the run: every keychain call after it would wait too.
    func withoutAPrompt<Answer: Sendable>(_ body: @escaping @Sendable () -> Answer) -> Answer {
        let answer = TestLockedBox<Answer?>(nil)
        let answered = expectation(description: "no prompt")
        DispatchQueue.global().async {
            answer.set(body())
            answered.fulfill()
        }
        wait(for: [answered], timeout: Self.promptSeconds)
        guard let given = answer.get() else { fatalError("macOS is asking for the keychain at the screen") }
        return given
    }
}

private final class RefusingKeyStore: KeyStore {
    func pairingKeyHex(for id: String) -> String? {
        nil
    }

    func setPairingKeyHex(_ keyHex: String, for id: String) -> Bool {
        false
    }

    func removePairingKey(for id: String) -> Bool {
        false
    }

    func certPin(for host: String) -> String? {
        nil
    }

    func setCertPin(_ fingerprintHex: String, for host: String) -> Bool {
        false
    }

    func removeCertPin(for host: String) {}
}
