// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.
//
// An install's identity belongs to one Mac. Migration Assistant, a Time
// Machine restore and a cloned disk copy the preferences and the login
// keychain to another Mac whole, and a PC would then take the two Macs for
// one device: each connection closes the other's session, each pairing undoes
// the other's. A login keychain item cannot be made to stay behind (that
// takes an entitlement this app does not have), so the install records which
// Mac it is on, and starts over as a new device when it wakes up on another.

import DishCore
import Foundation
import IOKit
import os

/// Which Mac this is.
protocol MacIdentifying {
    /// The hardware UUID; nil when macOS does not say.
    func hardwareUUID() -> String?
}

struct IOKitMac: MacIdentifying {

    static let platformExpertClass = "IOPlatformExpertDevice"

    func hardwareUUID() -> String? {
        let expert = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching(Self.platformExpertClass))
        guard expert != IO_OBJECT_NULL else { return nil }
        defer { IOObjectRelease(expert) }
        let property = IORegistryEntryCreateCFProperty(expert, kIOPlatformUUIDKey as CFString, kCFAllocatorDefault, 0)
        return property?.takeRetainedValue() as? String
    }
}

/// Decides, before anything reads the identity, whether it is this Mac's. It
/// covers all that names this device to a PC: the Satellite device id with its
/// pairing keys, and the Moonlight `uniqueid` with its key and certificate.
struct InstallIdentity {

    enum Standing: Equatable {
        /// This Mac's own, or macOS did not say which Mac this is.
        case kept
        /// Copied from another Mac: a new device now, with nothing of the old one left.
        case renewed
        /// Copied, and the keychain kept something of the old device: the next start renews again.
        case renewedInPart
    }

    static let macKey = "install_mac"
    private static let macLabel = "com.tinkernorth.dish.install-mac:"
    private static let log = Logger(subsystem: "com.tinkernorth.dish", category: "identity")

    let defaults: UserDefaults
    let mac: MacIdentifying
    /// Both return false when the keychain kept something.
    let removePairingKeys: () -> Bool
    let removeMoonlightIdentity: () -> Bool

    /// The names go first and this Mac is recorded last, once everything else is gone: whatever
    /// stops it on the way, the old names are never this Mac's and the next start begins again.
    func settle() -> Standing {
        guard let uuid = mac.hardwareUUID(), !uuid.isEmpty else { return .kept }
        let here = sha256FingerprintHex(Data((Self.macLabel + uuid).utf8))
        guard let recorded = defaults.string(forKey: Self.macKey) else {
            defaults.set(here, forKey: Self.macKey)
            return .kept
        }
        guard recorded != here else { return .kept }
        ConnectionStore.removeIdentity(from: defaults)
        MoonlightHostStore(defaults: defaults).removeIdentity()
        let keysGone = removePairingKeys()
        let moonlightGone = removeMoonlightIdentity()
        guard keysGone, moonlightGone else {
            Self.log.error("copied from another Mac; the keychain kept some of its keys, trying again at the next start")
            return .renewedInPart
        }
        defaults.set(here, forKey: Self.macKey)
        Self.log.notice("copied from another Mac; this one is a new device now")
        return .renewed
    }
}
