// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import Foundation

/// Persistent registry of remembered connections, per-satellite pairing keys
/// and TOFU cert pins. Remembered rows and `deviceId` live in `UserDefaults`
/// (the macOS analogue of QSettings / SharedPreferences); pairing keys and TOFU
/// cert pins live in the injected `KeyStore` (Keychain in production — gap G17)
/// with a one-time migration of any legacy `UserDefaults` entries.
///
/// Identity (contract §Identity, gap G11): rows are keyed on
/// `DiscoveredServer.id` — `mid:<machineId>` when the satellite advertises
/// one, else the legacy `wifi:<ip>:<udpPort>`. Rows persisted before
/// protocol-1 (no machineId) still load and are upgraded in place the first
/// time the box is seen with a stable id (`remember` collapses the legacy
/// ghost and carries its pairing key forward).
///
/// Cert pins are keyed by HOST (IP string) because the TLS layer only knows
/// the URL host at verify time; `remember` migrates the pin when a
/// machineId-matched satellite moves address. Pin accessors are lock-guarded —
/// the TOFU delegate verifies pins from URLSession's delegate queue while the
/// main actor may be writing. Ports dish-linux `Network/ConnectionStore`.
final class ConnectionStore {

    typealias CertPinVault = DishEngine.CertPinVault

    let defaults: UserDefaults
    private let keyStore: KeyStore
    /// The pairing keys as the manager reads them, off the main actor.
    let keyReader: PairingKeyReader
    /// Thread-safe TOFU pin accessor for TLS delegate callbacks.
    let pinVault: CertPinVault
    /// The pads' standing satellite bindings, beside the satellites they name.
    let bindingMemory: BindingMemoryStore
    /// Single owner of per-PC persisted preferences (MAC-29 / X-18).
    let pcPrefs: PcPreferencesStore
    private var rememberedCache: [RememberedWifi]?
    private var wifiListUnreadable = false
    var screenGrantsCache: [String: RememberedScreenGrant]?
    var screenGrantsUnreadable = false
    private static let deviceIdKey = "deviceId"
    private let wifiListKey = "wifi_list"
    private let legacyMigrationSentinel = "wifi_legacy_migrated_v1"
    /// Legacy pairing-key prefix — pre-G17 builds kept keys in UserDefaults.
    /// Still recognized for the one-time migration; never written anymore.
    private static let legacySharedKeyPrefix = "wifi_shared_key:"
    /// Legacy TOFU cert-pin prefix — earlier builds kept pins in UserDefaults.
    /// Still recognized for the one-time migration; never written anymore.
    private let legacyCertPinPrefix = "cert_pin:"

    init(defaults: UserDefaults, keyStore: KeyStore) {
        self.defaults = defaults
        self.keyStore = keyStore
        keyReader = PairingKeyReader(keyStore: keyStore)
        pinVault = CertPinVault(keyStore: keyStore)
        bindingMemory = BindingMemoryStore(defaults: defaults)
        pcPrefs = PcPreferencesStore(defaults: defaults)
        migrateLegacyKeys()
    }

    /// The first-run flags, over the same defaults as the rest of what this
    /// install remembers about itself.
    var onboarding: OnboardingPreferenceStore {
        OnboardingPreferenceStore(defaults: defaults)
    }

    // MARK: - Device id

    /// Stable per-install device id, generated once. Not a secret (it rides
    /// every REST call in `X-Device-Id`), so it lives in UserDefaults, which a
    /// migration copies to another Mac: `InstallIdentity` removes it there.
    func getOrCreateDeviceId() -> String {
        if let existing = defaults.string(forKey: Self.deviceIdKey) {
            return existing
        }
        let fresh = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
        defaults.set(fresh, forKey: Self.deviceIdKey)
        return fresh
    }

    /// Removes the device id and all that satellites said to that device: their
    /// screen grants and refusals, and the pairing keys an old build left in
    /// preferences.
    static func removeIdentity(from defaults: UserDefaults) {
        let legacyKeys = defaults.dictionaryRepresentation().keys.filter { $0.hasPrefix(legacySharedKeyPrefix) }
        for key in legacyKeys + [deviceIdKey, screenGrantsKey, refusalsKey] {
            defaults.removeObject(forKey: key)
        }
    }

    // MARK: - Remembered servers

    func remembered() -> [RememberedWifi] {
        if let cached = rememberedCache {
            return cached
        }
        let list: [RememberedWifi]
        switch PersistedJsonStore.loadDefaults([RememberedWifi].self, from: defaults, key: wifiListKey) {
        case .absent:
            wifiListUnreadable = false
            list = []
        case let .loaded(decoded):
            wifiListUnreadable = false
            list = decoded
        case .unreadable:
            wifiListUnreadable = true
            list = []
        }
        rememberedCache = list
        return list
    }

    /// Remember (insert or refresh) a satellite under its stable id, applying
    /// the protocol-1 identity rules:
    ///
    /// - a discovery result WITHOUT a machineId never mints a fresh row beside
    ///   a stable one — it only refreshes a known stable row at the same
    ///   address;
    /// - a result WITH a machineId collapses any legacy `wifi:` ghost rows at
    ///   the same address, carrying their pairing key forward;
    /// - when a known box comes back under a new IP, its TOFU cert pin
    ///   follows it (`migratePinOnAddressChange`).
    func remember(_ server: DiscoveredServer) {
        if isBlank(server.machineId), refreshKnownBox(server) {
            return
        }

        let id = server.id
        if !isBlank(server.machineId) {
            collapseLegacyGhosts(server, stableId: id)
        }

        let list = remembered()
        let entry = RememberedWifi(
            id: id,
            name: server.name,
            ip: server.ip,
            udpPort: server.udpPort,
            pairPort: server.pairPort,
            httpPort: server.httpPort,
            machineId: server.machineId
        )
        if list.first(where: { $0.id == id }) == entry {
            return
        }
        let oldIp = list.first { $0.id == id }?.ip
        migratePinOnAddressChange(oldIp: oldIp, newIp: server.ip)

        var updated = list
        updated.removeAll { $0.id == id }
        updated.append(entry)
        persist(updated)
    }

    /// Re-point remembered rows from a fresh discovery scan: a satellite whose
    /// machineId matches a remembered row (or that upgrades a legacy ip:port
    /// row) gets its endpoint refreshed IN PLACE, so auto-reconnect targets
    /// the current address after a DHCP move — no manual re-add. Never adds a
    /// new satellite. Ports dish-linux `refreshFromDiscovery`.
    func refreshFromDiscovery(_ discovered: [DiscoveredServer]) {
        let rows = remembered()
        let knownIds = Set(rows.map(\.id))

        for server in discovered {
            // A result without a machineId never re-points a remembered row.
            if isBlank(server.machineId) {
                continue
            }
            var eligible = knownIds.contains(server.id)
            if !eligible {
                // Or a legacy ip:port row this stable server is the upgrade of.
                eligible = rows.contains { row in
                    isBlank(row.machineId) && row.ip == server.ip && row.udpPort == server.udpPort
                }
            }
            if eligible {
                remember(server)
            }
        }
    }

    /// Replaces a remembered legacy `wifi:` row whose stable ID changed when the
    /// user edited its address. Preserves the existing pairing key and migrates
    /// the TLS pin without overwriting any pin already trusted at the new IP.
    func replaceLegacyRow(oldId: String, with server: DiscoveredServer) {
        guard oldId != server.id else {
            remember(server)
            return
        }
        let existingRows = remembered()
        let oldRow = existingRows.first { $0.id == oldId }
        if sharedKey(for: server.id) == nil, let oldKey = sharedKey(for: oldId) {
            setSharedKey(oldKey, for: server.id)
        }
        if let oldIp = oldRow?.ip, oldIp != server.ip {
            migratePinOnAddressChange(oldIp: oldIp, newIp: server.ip)
        }
        let entry = RememberedWifi(
            id: server.id,
            name: server.name,
            ip: server.ip,
            udpPort: server.udpPort,
            pairPort: server.pairPort,
            httpPort: server.httpPort,
            machineId: server.machineId
        )
        var updated = existingRows.filter { $0.id != oldId && $0.id != server.id }
        updated.append(entry)
        persist(updated)
        keyStore.removePairingKey(for: oldId)
        migratePerPcState(from: oldId, to: server.id)
        bindingMemory.migrateSatellite(from: oldId, to: server.id)
    }

    /// The row and its pin; the key stays until the satellite has been told
    /// (`forgetKey`), since the self-unpair's proof needs it.
    func forget(_ id: String) {
        var list = remembered()
        // Pin is keyed by IP; drop it via the row's IP before the row goes.
        if let row = list.first(where: { $0.id == id }) {
            forgetCertPin(host: row.ip)
        }
        list.removeAll { $0.id == id }
        persist(list)
        forgetPerPcState(for: id)
        bindingMemory.forgetSatellite(id)
    }

    private func persist(_ list: [RememberedWifi]) {
        rememberedCache = list
        guard !wifiListUnreadable else { return }
        if let data = try? JSONEncoder().encode(list) {
            defaults.set(data, forKey: wifiListKey)
        }
    }

    // MARK: - remember() helpers (see dish-linux ConnectionStore for the origin of each rule)

    /// The server advertised no machineId. Find an existing STABLE row (one
    /// that DID advertise one) at the same address and refresh its name +
    /// ports in place — don't mint an ip:port ghost beside it.
    private func refreshKnownBox(_ server: DiscoveredServer) -> Bool {
        var list = remembered()
        for (index, row) in list.enumerated()
            where !isBlank(row.machineId) && row.ip == server.ip && row.udpPort == server.udpPort
        {
            var refreshed = row
            refreshed.name = server.name
            refreshed.pairPort = server.pairPort
            refreshed.httpPort = server.httpPort
            if refreshed != row {
                list[index] = refreshed
                persist(list)
            }
            return true
        }
        return false
    }
}

extension ConnectionStore {
    /// The box just gained a stable id. For every legacy row (no machineId)
    /// at the same address: carry its pairing key forward to the stable id
    /// (the stable row's own key wins if it already has one), then drop the
    /// ghost's key + row.
    private func collapseLegacyGhosts(_ server: DiscoveredServer, stableId: String) {
        var list = remembered()
        var changed = false
        for row in list
            where isBlank(row.machineId) && row.ip == server.ip && row.udpPort == server.udpPort
        {
            if sharedKey(for: stableId) == nil, let ghostKey = sharedKey(for: row.id) {
                setSharedKey(ghostKey, for: stableId)
            }
            keyStore.removePairingKey(for: row.id)
            migratePerPcState(from: row.id, to: stableId)
            bindingMemory.migrateSatellite(from: row.id, to: stableId)
            changed = true
        }
        if changed {
            list.removeAll { row in
                isBlank(row.machineId) && row.ip == server.ip && row.udpPort == server.udpPort
            }
            persist(list)
        }
    }

    /// The cert pin follows the box (pin keyed by IP). A pin already trusted
    /// at the new address is NOT overwritten; the old-address pin is ALWAYS
    /// dropped.
    private func migratePinOnAddressChange(oldIp: String?, newIp: String) {
        guard let oldIp, oldIp != newIp else { return }
        if certPin(host: newIp) == nil, let oldPin = certPin(host: oldIp) {
            setCertPin(host: newIp, fingerprintHex: oldPin)
        }
        forgetCertPin(host: oldIp)
    }

    private func isBlank(_ string: String) -> Bool {
        string.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    // MARK: - Per-satellite pairing key (hex, Keychain-backed)

    func sharedKey(for id: String) -> String? {
        keyStore.pairingKeyHex(for: id)
    }

    func setSharedKey(_ keyHex: String, for id: String) {
        keyStore.setPairingKeyHex(keyHex, for: id)
    }

    /// Drop only the pairing key (terminal 401 / close-notify(unpaired)): the
    /// row survives so the UI can park it on "Needs pairing".
    func forgetKey(for id: String) {
        keyStore.removePairingKey(for: id)
    }

    // MARK: - TOFU cert pins (SHA-256 fingerprint hex, keyed by host/IP)

    /// The stored pin for `host`, or nil when never pinned. An empty string
    /// is normalized away at write time, so nil is the only "never pinned"
    /// signal (`tofuVerdict` treats an empty stored pin as a real pin).
    func certPin(host: String) -> String? {
        pinVault.certPin(host: host)
    }

    func setCertPin(host: String, fingerprintHex: String) {
        pinVault.setCertPin(host: host, fingerprintHex: fingerprintHex)
    }

    func forgetCertPin(host: String) {
        pinVault.forgetCertPin(host: host)
    }
}

private extension ConnectionStore {

    /// One-time migration of pairing keys and TOFU cert pins persisted in
    /// UserDefaults by earlier builds. Each entry is copied into the KeyStore
    /// and removed from defaults only when the store accepted the write (a
    /// refused Keychain never loses the only copy). An existing KeyStore entry
    /// wins — defaults can't downgrade a newer key or pin. Sets a sentinel flag
    /// once all legacy entries succeed so subsequent launches skip scanning
    /// `dictionaryRepresentation()`.
    func migrateLegacyKeys() {
        guard !defaults.bool(forKey: legacyMigrationSentinel) else { return }
        let entries = defaults.dictionaryRepresentation()
        let keysMigrated = migrateLegacyDefaults(
            entries: entries,
            prefix: Self.legacySharedKeyPrefix,
            hasExisting: { keyStore.pairingKeyHex(for: $0) != nil },
            write: { keyStore.setPairingKeyHex($0, for: $1) }
        )
        let pinsMigrated = migrateLegacyDefaults(
            entries: entries,
            prefix: legacyCertPinPrefix,
            hasExisting: { pinVault.certPin(host: $0) != nil },
            write: { pinVault.writeCertPin(host: $1, fingerprintHex: $0) }
        )
        if keysMigrated, pinsMigrated {
            defaults.set(true, forKey: legacyMigrationSentinel)
        }
    }

    func migrateLegacyDefaults(
        entries: [String: Any],
        prefix: String,
        hasExisting: (String) -> Bool,
        write: (String, String) -> Bool
    ) -> Bool {
        var allMigrated = true
        for (key, value) in entries where key.hasPrefix(prefix) {
            let account = String(key.dropFirst(prefix.count))
            guard !account.isEmpty, let stored = value as? String, !stored.isEmpty else {
                defaults.removeObject(forKey: key)
                continue
            }
            if hasExisting(account) || write(stored, account) {
                defaults.removeObject(forKey: key)
            } else {
                allMigrated = false
            }
        }
        return allMigrated
    }
}
