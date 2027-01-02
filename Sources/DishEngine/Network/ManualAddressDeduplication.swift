// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import Foundation

/// Single pure owner for resolving manually typed Satellite and Moonlight
/// addresses against already-remembered and scan-discovered hosts so typing an
/// address a scan already lists never mints a second identity or duplicate card
/// (`MAC-31`).
enum ManualAddressDeduplication {

    /// Resolves a manually typed Satellite endpoint against remembered rows,
    /// scan-discovered servers, and pooled connections, carrying forward any
    /// known stable `machineId`, display name, and MAC address.
    static func resolveSatelliteCandidate(
        host: String,
        resolvedIp: String,
        controlPort: Int,
        udpPort: Int,
        remembered: [RememberedWifi],
        discovered: [DiscoveredServer],
        pooled: [DiscoveredServer]
    ) -> DiscoveredServer {
        let rememberedMatches = remembered.filter { $0.ip == resolvedIp && $0.udpPort == udpPort }
        let discoveredMatches = discovered.filter { $0.ip == resolvedIp && $0.udpPort == udpPort }
        let pooledMatches = pooled.filter { $0.ip == resolvedIp && $0.udpPort == udpPort }

        let allMatches = rememberedMatches.map { $0.toDiscovered() } + discoveredMatches + pooledMatches
        let canonical = allMatches.first { !isBlank($0.machineId) } ?? allMatches.first

        let nameCandidates = [
            canonical?.name,
            rememberedMatches.first?.name,
            discoveredMatches.first?.name,
            pooledMatches.first?.name
        ]
        let name = nameCandidates.compactMap(\.self).first { !isBlank($0) } ?? host
        let machineId = canonical?.machineId ?? ""
        let macAddress = allMatches.compactMap { normalizeMacAddress($0.macAddress) }.first

        return DiscoveredServer(
            name: name,
            ip: resolvedIp,
            udpPort: udpPort,
            pairPort: controlPort,
            httpPort: controlPort,
            machineId: machineId,
            macAddress: macAddress,
            source: .manual
        )
    }

    struct ResolvedMoonlightHost {
        let host: MoonlightHost
        let canonicalId: String
        let existingRemembered: RememberedMoonlightHost?
    }

    /// Resolves a manually probed Moonlight host against remembered (paired or
    /// unpaired) and scan-discovered hosts so typing an IP or hostname for an
    /// already-known PC reuses its canonical identity instead of minting a duplicate.
    static func resolveMoonlightHost(
        typedAddress: String,
        httpPort: UInt16,
        httpsPort: UInt16,
        info: MoonlightServerInfo,
        remembered: [RememberedMoonlightHost],
        discovered: [MoonlightHost]
    ) -> ResolvedMoonlightHost {
        let keys = MoonlightMatchKeys(
            typedAddress: typedAddress,
            typedId: MoonlightHostStore.hostId(address: typedAddress),
            uniqueId: trimmedNonEmpty(info.uniqueId),
            localIp: trimmedNonEmpty(info.localIp)
        )
        let infoMac = normalizeMacAddress(info.mac)
        let existingRemembered = findMatchingRemembered(keys, mac: infoMac, in: remembered)
        let existingDiscovered = findMatchingDiscovered(keys, mac: infoMac, in: discovered)
        let canonicalAddress = chooseCanonicalAddress(
            typedAddress: typedAddress,
            infoLocalIp: keys.localIp,
            remembered: existingRemembered,
            discovered: existingDiscovered
        )
        let canonicalId = MoonlightHostStore.hostId(address: canonicalAddress)
        let nameCandidates = [
            trimmedNonEmpty(info.hostname),
            trimmedNonEmpty(existingRemembered?.name),
            trimmedNonEmpty(existingDiscovered?.name)
        ]
        let resolvedName = nameCandidates.compactMap(\.self).first ?? canonicalAddress
        let resolvedUniqueId = keys.uniqueId
            ?? trimmedNonEmpty(existingRemembered?.uniqueId)
            ?? trimmedNonEmpty(existingDiscovered?.uniqueId)
            ?? ""
        let resolvedMac = infoMac
            ?? normalizeMacAddress(existingRemembered?.macAddress)
            ?? normalizeMacAddress(existingDiscovered?.macAddress)

        let host = MoonlightHost(
            name: resolvedName,
            address: canonicalAddress,
            httpPort: info.externalPort ?? httpPort,
            httpsPort: info.httpsPort ?? httpsPort,
            uniqueId: resolvedUniqueId,
            manual: existingDiscovered?.manual ?? true,
            vendor: info.vendor,
            macAddress: resolvedMac
        )
        return ResolvedMoonlightHost(host: host, canonicalId: canonicalId, existingRemembered: existingRemembered)
    }

    /// True when two Moonlight host entries refer to the same machine (by id,
    /// case-insensitive address, non-empty `uniqueId`, or normalized MAC).
    static func sameMoonlightHost(_ lhs: MoonlightHost, _ rhs: MoonlightHost) -> Bool {
        if lhs.id == rhs.id {
            return true
        }
        if !lhs.address.isEmpty, lhs.address.caseInsensitiveCompare(rhs.address) == .orderedSame {
            return true
        }
        if !lhs.uniqueId.isEmpty, lhs.uniqueId == rhs.uniqueId {
            return true
        }
        if let macA = normalizeMacAddress(lhs.macAddress),
           let macB = normalizeMacAddress(rhs.macAddress),
           macA == macB
        {
            return true
        }
        return false
    }

    private struct MoonlightMatchKeys {
        let typedAddress: String
        let typedId: String
        let uniqueId: String?
        let localIp: String?
    }

    private static func findMatchingRemembered(
        _ keys: MoonlightMatchKeys,
        mac: String?,
        in remembered: [RememberedMoonlightHost]
    ) -> RememberedMoonlightHost? {
        if let byId = remembered.first(where: { $0.id == keys.typedId }) {
            return byId
        }
        if let uniqueId = keys.uniqueId, let byUid = remembered.first(where: { !$0.uniqueId.isEmpty && $0.uniqueId == uniqueId }) {
            return byUid
        }
        if let localIp = keys.localIp, let byIp = remembered.first(where: { $0.address.caseInsensitiveCompare(localIp) == .orderedSame }) {
            return byIp
        }
        if let mac, let byMac = remembered.first(where: { normalizeMacAddress($0.macAddress) == mac }) {
            return byMac
        }
        return remembered.first { $0.address.caseInsensitiveCompare(keys.typedAddress) == .orderedSame }
    }

    private static func findMatchingDiscovered(
        _ keys: MoonlightMatchKeys,
        mac: String?,
        in discovered: [MoonlightHost]
    ) -> MoonlightHost? {
        if let byId = discovered.first(where: { $0.id == keys.typedId }) {
            return byId
        }
        if let uniqueId = keys.uniqueId, let byUid = discovered.first(where: { !$0.uniqueId.isEmpty && $0.uniqueId == uniqueId }) {
            return byUid
        }
        if let localIp = keys.localIp, let byIp = discovered.first(where: { $0.address.caseInsensitiveCompare(localIp) == .orderedSame }) {
            return byIp
        }
        if let mac, let byMac = discovered.first(where: { normalizeMacAddress($0.macAddress) == mac }) {
            return byMac
        }
        return discovered.first { $0.address.caseInsensitiveCompare(keys.typedAddress) == .orderedSame }
    }

    private static func chooseCanonicalAddress(
        typedAddress: String,
        infoLocalIp: String?,
        remembered: RememberedMoonlightHost?,
        discovered: MoonlightHost?
    ) -> String {
        if let discovered {
            let matchesTyped = discovered.address.caseInsensitiveCompare(typedAddress) == .orderedSame
            let matchesLocalIp = infoLocalIp.map { discovered.address.caseInsensitiveCompare($0) == .orderedSame } ?? false
            if matchesTyped || matchesLocalIp {
                return discovered.address
            }
        }
        if let remembered {
            let matchesTyped = remembered.address.caseInsensitiveCompare(typedAddress) == .orderedSame
            let matchesLocalIp = infoLocalIp.map { remembered.address.caseInsensitiveCompare($0) == .orderedSame } ?? false
            if matchesTyped || matchesLocalIp {
                return remembered.address
            }
        }
        if let discovered {
            return discovered.address
        }
        return typedAddress
    }

    private static func isBlank(_ text: String) -> Bool {
        text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private static func trimmedNonEmpty(_ text: String?) -> String? {
        guard let trimmed = text?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return nil
        }
        return trimmed
    }
}
