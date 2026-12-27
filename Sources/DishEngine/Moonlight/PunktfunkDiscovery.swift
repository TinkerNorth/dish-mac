// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.
//
// Concurrent `_punktfunk._udp.` Bonjour discovery + Day-1 `--gamestream`
// interop (D-98): discovers Punktfunk hosts on the LAN alongside `_satellite._udp`
// and `_nvstream._tcp`, normalizing them into `MoonlightHost(vendor: .punktfunk)`
// for Day-1 streaming while keeping a clean seam for Punktfunk's native wire
// transport (`PunktfunkTransportAdapter`).

import DishCore
import Foundation

/// Punktfunk LAN discovery (`_punktfunk._udp.`).
enum PunktfunkDiscovery {
    static let serviceType = "_punktfunk._udp."
    static let defaultTimeoutMs = 4000
    static let txtKeys = ["mac", "port", "http_port", "https_port", "gamestream", "v"]

    static func discoverOutcome(timeoutMs: Int = defaultTimeoutMs) async -> BonjourScan.Outcome<MoonlightHost> {
        await BonjourScan.discover(serviceType: serviceType, txtKeys: txtKeys, timeoutMs: timeoutMs) { name, host, txt in
            let parsed = parseRecord(name: name, host: host, txt: txt)
            return (parsed.id, parsed)
        }
    }

    static func browseContinuously(
        onUpdate: @escaping @Sendable ([MoonlightHost], Bool) -> Void
    ) -> DiscoveryBrowseHandle {
        BonjourScan.browseContinuously(serviceType: serviceType, txtKeys: txtKeys, onUpdate: onUpdate) { name, host, txt in
            let parsed = parseRecord(name: name, host: host, txt: txt)
            return (parsed.id, parsed)
        }
    }

    static func parseRecord(name: String, host: String, txt: [String: String]) -> MoonlightHost {
        let httpPort = txt["http_port"].flatMap(UInt16.init) ?? MoonlightProtocol.httpPort
        let httpsPort = txt["https_port"].flatMap(UInt16.init) ?? MoonlightProtocol.httpsPort
        let mac = normalizeMacAddress(txt["mac"])
        return MoonlightHost(
            name: name.isEmpty ? host : name,
            address: host,
            httpPort: httpPort,
            httpsPort: httpsPort,
            uniqueId: "",
            manual: false,
            vendor: .punktfunk,
            macAddress: mac
        )
    }
}

/// Normalizes a MAC address (`AA:BB:CC:DD:EE:FF` or `aa-bb-...`) into uppercase colon-separated form.
package func normalizeMacAddress(_ raw: String?) -> String? {
    guard let raw else { return nil }
    let hexOnly = raw.uppercased().filter(\.isHexDigit)
    guard hexOnly.count == 12 else { return nil }
    var pairs: [String] = []
    pairs.reserveCapacity(6)
    var index = hexOnly.startIndex
    for _ in 0 ..< 6 {
        let next = hexOnly.index(index, offsetBy: 2)
        pairs.append(String(hexOnly[index ..< next]))
        index = next
    }
    return pairs.joined(separator: ":")
}
