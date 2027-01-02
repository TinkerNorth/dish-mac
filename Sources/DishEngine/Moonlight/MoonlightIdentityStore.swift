// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.
//
// The dish's persistent Moonlight identity: one RSA-2048 key, born in the
// keychain so macOS can assemble the SecIdentity that mutual TLS presents,
// and the self-signed certificate around it, generated once and used for
// every host. The pairing signs with the key and hashes the certificate's
// signature bytes; every HTTPS call afterwards authenticates with the same
// key, which is how a host knows a paired client.

import DishCore
import Foundation
import Security

final class MoonlightIdentityStore: MoonlightClientIdentity, MoonlightSignatureVerifier {
    static let keyTag = Data("com.tinkernorth.dish.moonlight-identity".utf8)
    static let keyLabel = "Dish Moonlight client key"
    static let keyBits = 2048

    let privateKey: SecKey
    let certificateDER: Data
    let certificate: SecCertificate
    private let keychain: SecKeychain?
    private let resolved = TrackedLock<UncheckedTransfer<SecIdentity?>?>(nil, "moonlight.identity")

    init(privateKey: SecKey, certificateDER: Data, certificate: SecCertificate, keychain: SecKeychain?) {
        self.privateKey = privateKey
        self.certificateDER = certificateDER
        self.certificate = certificate
        self.keychain = keychain
    }

    var certificatePem: String {
        MoonlightCertificate.pem(fromDer: certificateDER)
    }

    var certificateSignature: Data {
        MoonlightCertificate.signatureBytes(der: certificateDER) ?? Data()
    }

    var fingerprintHex: String {
        MoonlightCertificate.fingerprintHex(der: certificateDER)
    }

    func sign(_ data: Data) -> Data? {
        SecKeyCreateSignature(privateKey, .rsaSignatureMessagePKCS1v15SHA256, data as CFData, nil) as Data?
    }

    /// The host's RSA-SHA256 signature, checked with the key inside the certificate it sent.
    func verify(certificatePem: String, data: Data, signature: Data) -> Bool {
        guard let der = MoonlightCertificate.der(fromPem: certificatePem),
              let certificate = SecCertificateCreateWithData(nil, der as CFData),
              let publicKey = SecCertificateCopyKey(certificate) else { return false }
        return SecKeyVerifySignature(publicKey, .rsaSignatureMessagePKCS1v15SHA256, data as CFData, signature as CFData, nil)
    }

    /// The identity mutual TLS presents; nil when the key did not come from a keychain. The keychain
    /// answers outside the lock, and of two answers at once the first stands.
    func secIdentity() -> SecIdentity? {
        if let known = resolved.withLock({ $0 }) {
            return known.value
        }
        blockingRegion("moonlight.keychain")
        var identity: SecIdentity?
        let status = SecIdentityCreateWithCertificate(keychain, certificate, &identity)
        let answer = UncheckedTransfer(value: status == errSecSuccess ? identity : nil)
        return resolved.withLock { stored in
            let kept = stored ?? answer
            stored = kept
            return kept.value
        }
    }

    /// The stored identity, or a fresh one minted into the keychain; nil when
    /// the keychain refuses. `keychain` nil means the user's own keychains, as
    /// the app uses; a test hands in a throwaway file keychain.
    static func loadOrCreate(keychain: SecKeychain?, now: Date = Date()) -> MoonlightIdentityStore? {
        let stored = findKey(keychain: keychain)
        if let stored, let certificate = findCertificate(stored.publicKeyHash, keychain: keychain) {
            return MoonlightIdentityStore(
                privateKey: stored.key,
                certificateDER: SecCertificateCopyData(certificate) as Data,
                certificate: certificate,
                keychain: keychain
            )
        }
        guard let key = stored?.key ?? createKey(keychain: keychain),
              let der = MoonlightCertificateMint.selfSigned(privateKey: key, now: now),
              let certificate = SecCertificateCreateWithData(nil, der as CFData) else { return nil }
        var add: [CFString: Any] = [kSecValueRef: certificate]
        if let keychain {
            add[kSecUseKeychain] = keychain
        }
        let status = SecItemAdd(add as CFDictionary, nil)
        guard status == errSecSuccess || status == errSecDuplicateItem else { return nil }
        return MoonlightIdentityStore(privateKey: key, certificateDER: der, certificate: certificate, keychain: keychain)
    }

    /// Deletes EVERY stored Dish Moonlight identity item (`kSecMatchLimitAll`),
    /// certificates first because only their private keys name them. Returns false
    /// on the first keychain refusal, so the next start retries cleanly (`#158`).
    static func removeStored(keychain: SecKeychain?) -> Bool {
        let (keys, status) = findAllKeys(keychain: keychain)
        guard status == errSecSuccess || status == errSecItemNotFound else { return false }
        let hashes = uniquePublicKeyHashes(from: keys)
        return hashes.allSatisfy { removeAll(certificateQuery($0), keychain: keychain) }
            && removeAll(keyQuery(kSecAttrKeyClassPrivate), keychain: keychain)
            && removeAll(keyQuery(kSecAttrKeyClassPublic), keychain: keychain)
    }

    /// By reference, never by query: in the file-based keychain macOS ignores an attribute it does not
    /// support (developer.apple.com/forums/thread/724013), and a delete would then take another app's item.
    /// Uses `kSecMatchLimitAll` so duplicate copies left by an interrupted mint or restore are all removed.
    private static func removeAll(_ query: [CFString: Any], keychain: SecKeychain?) -> Bool {
        let (items, status) = lookUpAll(query, keychain: keychain)
        guard status != errSecItemNotFound else { return true }
        guard status == errSecSuccess else { return false }
        for item in items {
            guard SecItemDelete([kSecValueRef: item] as CFDictionary) == errSecSuccess else {
                return false
            }
        }
        return true
    }

    private static func uniquePublicKeyHashes(from keys: [(key: SecKey, publicKeyHash: Data)]) -> [Data] {
        var seen: Set<Data> = []
        return keys.map(\.publicKeyHash).filter { seen.insert($0).inserted }
    }

    /// The hash that names the key's certificate comes off the keychain item. The key itself knows it
    /// too (`SecKeyCopyAttributes`), but exports itself with the answer, and macOS prompts for that in
    /// any build other than the one that made the key.
    private static func findKey(keychain: SecKeychain?) -> (key: SecKey, publicKeyHash: Data)? {
        var query = keyQuery(kSecAttrKeyClassPrivate)
        query[kSecReturnAttributes] = true
        query[kSecMatchLimit] = kSecMatchLimitOne
        guard let item = lookUp(query, keychain: keychain).item as? [String: AnyObject],
              let parsed = parseKeyRecord(item) else { return nil }
        return parsed
    }

    private static func findAllKeys(keychain: SecKeychain?) -> (keys: [(key: SecKey, publicKeyHash: Data)], status: OSStatus) {
        var query = keyQuery(kSecAttrKeyClassPrivate)
        query[kSecReturnAttributes] = true
        let (items, status) = lookUpAll(query, keychain: keychain)
        guard status == errSecSuccess else { return ([], status) }
        return (items.compactMap { ($0 as? [String: AnyObject]).flatMap(parseKeyRecord) }, status)
    }

    private static func parseKeyRecord(_ item: [String: AnyObject]) -> (key: SecKey, publicKeyHash: Data)? {
        guard let key = item[kSecValueRef as String], CFGetTypeID(key) == SecKeyGetTypeID(),
              let hash = item[kSecAttrApplicationLabel as String] as? Data else { return nil }
        return (unsafeDowncast(key, to: SecKey.self), hash)
    }

    private static func findCertificate(_ publicKeyHash: Data, keychain: SecKeychain?) -> SecCertificate? {
        var query = certificateQuery(publicKeyHash)
        query[kSecMatchLimit] = kSecMatchLimitOne
        guard let item = lookUp(query, keychain: keychain).item,
              CFGetTypeID(item) == SecCertificateGetTypeID() else { return nil }
        return unsafeDowncast(item, to: SecCertificate.self)
    }

    private static func keyQuery(_ keyClass: CFString) -> [CFString: Any] {
        [kSecClass: kSecClassKey, kSecAttrApplicationTag: keyTag, kSecAttrKeyType: kSecAttrKeyTypeRSA, kSecAttrKeyClass: keyClass]
    }

    private static func certificateQuery(_ publicKeyHash: Data) -> [CFString: Any] {
        [kSecClass: kSecClassCertificate, kSecAttrPublicKeyHash: publicKeyHash]
    }

    private static func lookUp(_ query: [CFString: Any], keychain: SecKeychain?) -> (item: CFTypeRef?, status: OSStatus) {
        var query = query
        query[kSecReturnRef] = true
        if let keychain {
            query[kSecMatchSearchList] = [keychain]
        }
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        return (status == errSecSuccess ? item : nil, status)
    }

    private static func lookUpAll(_ query: [CFString: Any], keychain: SecKeychain?) -> (items: [AnyObject], status: OSStatus) {
        var query = query
        query[kSecReturnRef] = true
        query[kSecMatchLimit] = kSecMatchLimitAll
        if let keychain {
            query[kSecMatchSearchList] = [keychain]
        }
        var found: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &found)
        guard status == errSecSuccess else { return ([], status) }
        if let array = found as? [AnyObject] {
            return (array, status)
        }
        if let single = found {
            return ([single], status)
        }
        return ([], status)
    }

    /// The key is born inside the keychain: a key merely added by reference is
    /// not one `SecIdentityCreateWithCertificate` can match.
    private static func createKey(keychain: SecKeychain?) -> SecKey? {
        var attributes: [CFString: Any] = [
            kSecAttrKeyType: kSecAttrKeyTypeRSA,
            kSecAttrKeySizeInBits: keyBits,
            kSecAttrIsPermanent: true,
            kSecAttrApplicationTag: keyTag,
            kSecAttrLabel: keyLabel
        ]
        if let keychain {
            attributes[kSecUseKeychain] = keychain
        }
        return SecKeyCreateRandomKey(attributes as CFDictionary, nil)
    }
}
