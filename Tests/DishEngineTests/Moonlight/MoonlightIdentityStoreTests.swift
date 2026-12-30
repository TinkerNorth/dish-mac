// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import Security
import XCTest
@testable import DishEngine

/// The dish's Moonlight identity in a throwaway keychain: minted once, read
/// back the same, a certificate macOS parses, a key that signs and an
/// identity mutual TLS can present.
final class MoonlightIdentityStoreTests: XCTestCase {

    private static let oneDay: TimeInterval = 24 * 60 * 60

    private var keychain: SecKeychain!

    override func setUpWithError() throws {
        try super.setUpWithError()
        guard let shared = FakeSatelliteThrowawayKeychain.shared else { throw XCTSkip("no throwaway keychain on this runner") }
        keychain = shared
    }

    func testMintedOnceAndReadBackTheSame() throws {
        let previousLaunch = Date().addingTimeInterval(-Self.oneDay)
        let first = try XCTUnwrap(MoonlightIdentityStore.loadOrCreate(keychain: keychain, now: previousLaunch))
        let second = try XCTUnwrap(MoonlightIdentityStore.loadOrCreate(keychain: keychain))
        XCTAssertEqual(first.certificateDER, second.certificateDER, "the same identity for every host, every launch")
        XCTAssertEqual(first.fingerprintHex, second.fingerprintHex)
        XCTAssertEqual(first.fingerprintHex.count, 64)
    }

    func testTheCertificateIsOneMacOSParsesWithTheReferenceSubject() throws {
        let identity = try XCTUnwrap(MoonlightIdentityStore.loadOrCreate(keychain: keychain))
        let certificate = try XCTUnwrap(SecCertificateCreateWithData(nil, identity.certificateDER as CFData))
        XCTAssertEqual(SecCertificateCopySubjectSummary(certificate) as String?, MoonlightCertificateMint.subjectCommonName)
        XCTAssertEqual(identity.certificateSignature.count, 256, "an RSA-2048 signature")
        XCTAssertEqual(MoonlightCertificate.der(fromPem: identity.certificatePem), identity.certificateDER, "the PEM round-trips")
        XCTAssertTrue(identity.certificatePem.hasPrefix("-----BEGIN CERTIFICATE-----\n"))
        XCTAssertNotNil(SecCertificateCopyKey(certificate), "the public key is readable")
    }

    func testTheKeySignsAndTheVerifierChecksWithTheCertificatesKey() throws {
        let identity = try XCTUnwrap(MoonlightIdentityStore.loadOrCreate(keychain: keychain))
        let secret = Data((0 ..< 16).map { UInt8($0) })
        let signature = try XCTUnwrap(identity.sign(secret))
        XCTAssertEqual(signature.count, 256)
        XCTAssertTrue(identity.verify(certificatePem: identity.certificatePem, data: secret, signature: signature))
        var forged = signature
        forged[0] ^= 0x01
        XCTAssertFalse(identity.verify(certificatePem: identity.certificatePem, data: secret, signature: forged))
        XCTAssertFalse(identity.verify(certificatePem: "not a certificate", data: secret, signature: signature))
    }

    func testAnIdentityMutualTlsCanPresent() throws {
        let identity = try XCTUnwrap(MoonlightIdentityStore.loadOrCreate(keychain: keychain))
        XCTAssertNotNil(identity.secIdentity(), "the key was born in the keychain")
    }

    func testAsn1TimeSwitchesFromUtcTimeToGeneralizedTimeAt2050() throws {
        let utc2049 = try XCTUnwrap(ISO8601DateFormatter().date(from: "2049-12-31T23:59:59Z"))
        let encoded2049 = MoonlightCertificateMint.asn1Time(utc2049)
        XCTAssertEqual(encoded2049.first, 0x17, "years before 2050 must encode as UTCTime (0x17)")
        XCTAssertEqual(String(bytes: encoded2049.dropFirst(2), encoding: .ascii), "491231235959Z")

        let gen2050 = try XCTUnwrap(ISO8601DateFormatter().date(from: "2050-01-01T00:00:00Z"))
        let encoded2050 = MoonlightCertificateMint.asn1Time(gen2050)
        XCTAssertEqual(encoded2050.first, 0x18, "years >= 2050 must encode as GeneralizedTime (0x18)")
        XCTAssertEqual(String(bytes: encoded2050.dropFirst(2), encoding: .ascii), "20500101000000Z")

        let mintDate2030 = try XCTUnwrap(ISO8601DateFormatter().date(from: "2030-06-01T12:00:00Z"))
        let attrs: [String: Any] = [
            kSecAttrKeyType as String: kSecAttrKeyTypeRSA,
            kSecAttrKeySizeInBits as String: 2048
        ]
        let key = try XCTUnwrap(SecKeyCreateRandomKey(attrs as CFDictionary, nil))
        let der = try XCTUnwrap(MoonlightCertificateMint.selfSigned(privateKey: key, now: mintDate2030))
        XCTAssertNotNil(der.range(of: Data([0x18, 0x0F]) + Data("2050".utf8)), "notAfter in 2050 must use GeneralizedTime tag 0x18")
        XCTAssertNotNil(SecCertificateCreateWithData(nil, der as CFData), "macOS Security must parse GeneralizedTime cert")
    }
}

#if LOCK_STATS
/// The lock-statistics job runs this one by its name.
final class MoonlightIdentityLockLawTests: XCTestCase {

    func testTheKeychainIsAskedOnceAndOutsideTheLock() throws {
        let minted = try FakeSatelliteCertificateMint.mint(commonName: "lock law")
        let identity = MoonlightIdentityStore(
            privateKey: minted.privateKey,
            certificateDER: minted.certificateDER,
            certificate: minted.certificate,
            keychain: nil
        )
        resetLockStats()
        _ = identity.secIdentity()
        _ = identity.secIdentity()

        let snapshot = lockStatsSnapshot()
        XCTAssertEqual(snapshot.regions["moonlight.keychain"], 1, "the answer is kept, even when there is none")
        XCTAssertEqual(snapshot.blocking, [:], "no lock waits for the keychain")
    }
}
#endif
