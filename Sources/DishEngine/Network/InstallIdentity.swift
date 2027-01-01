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
    func hardwareUUID() -> String? {
        let expert = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPlatformExpertDevice"))
        guard expert != IO_OBJECT_NULL else { return nil }
        defer { IOObjectRelease(expert) }
        let property = IORegistryEntryCreateCFProperty(expert, kIOPlatformUUIDKey as CFString, kCFAllocatorDefault, 0)
        return property?.takeRetainedValue() as? String
    }
}

/// The one owner of whose identity this is. It covers all that names this device to a PC: the
/// Satellite device id with its pairing keys, and the Moonlight `uniqueid` with its key and
/// certificate. The stores are cleared from here and never learn about hardware.
struct InstallIdentity {

    enum Standing: Equatable {
        /// Whatever the stores and the keychain hold is this Mac's.
        case own
        /// The keychain kept something of another Mac's, which this run must not present to a PC.
        case mixed
    }

    static let macKey = "install_mac"
    private static let log = Logger(subsystem: "com.tinkernorth.dish", category: "identity")

    /// Returns a `KeyStore` safe for `standing`: `.own` uses the backing store
    /// directly; `.mixed` blocks reading kept Satellite pairing keys from another Mac.
    static func effectiveKeyStore(standing: Standing, backing: KeyStore) -> KeyStore {
        standing == .own ? backing : MixedStandingKeyStore(wrapping: backing)
    }

    let defaults: UserDefaults
    let mac: MacIdentifying
    /// The ids of the pairing keys the keychain holds; nil when it does not say.
    let pairingKeyIds: () -> [String]?
    /// Both return false when the keychain kept something.
    let removePairingKey: (String) -> Bool
    let removeMoonlightIdentity: () -> Bool

    /// Runs before anything reads the identity.
    func settle() -> Standing {
        let here = installMacMark(hardwareUUID: mac.hardwareUUID())
        switch installVerdict(recorded: defaults.string(forKey: Self.macKey), here: here) {
        case .keep:
            return .own
        case .adopt:
            defaults.set(here, forKey: Self.macKey)
            return .own
        case .renew:
            guard clear() else {
                Self.log.error("copied from another Mac; the keychain kept some of its keys, trying again at the next start")
                return .mixed
            }
            defaults.set(here, forKey: Self.macKey)
            Self.log.notice("copied from another Mac; this one is a new device now")
            return .own
        }
    }

    /// The names go first, and this Mac is recorded once all of it is gone: whatever stops it on the
    /// way, the old names are never this Mac's and the next start begins again.
    ///
    /// The app waits here, before it has a window: a locked keychain answers only once the user has
    /// answered macOS. So the first refusal ends the questions of this start.
    private func clear() -> Bool {
        ConnectionStore.removeIdentity(from: defaults)
        MoonlightHostStore(defaults: defaults).removeIdentity()
        guard let ids = pairingKeyIds() else { return false }
        return ids.allSatisfy(removePairingKey) && removeMoonlightIdentity()
    }
}
