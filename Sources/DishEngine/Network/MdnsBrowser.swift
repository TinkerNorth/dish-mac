// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.
//
// Discovers Satellite servers advertised over mDNS / Bonjour as the
// `_satellite._udp` service, with the ports and the stable machine id read
// from the TXT record. The browse itself is `BonjourScan`.

import DishCore
import Foundation
import Network

enum MdnsBrowser {
    /// The DNS-SD service type. The trailing dot is required by `NWBrowser`.
    static let serviceType = "_satellite._udp."
    static let defaultTimeoutMs = BonjourScan.defaultTimeoutMs
    /// `mid` is the satellite's stable machineId (contract §Identity), the
    /// key remembered satellites are stored under.
    static let txtKeys = ["udp", "pair", "http", "mid", "mac"]

    /// Browse for `timeoutMs`, resolving every advertised satellite to a
    /// `DiscoveredServer`, and say whether macOS refused the app the local
    /// network meanwhile. Never throws; an empty LAN yields no servers.
    static func discover(timeoutMs: Int = defaultTimeoutMs) async -> BonjourScan.Outcome<DiscoveredServer> {
        await BonjourScan.discover(serviceType: serviceType, txtKeys: txtKeys, timeoutMs: timeoutMs) { name, host, txt in
            let server = makeServer(name: name, host: host, txt: txt)
            return (server.id, server)
        }
    }

    static func browseContinuously(
        onUpdate: @escaping @Sendable ([DiscoveredServer], Bool) -> Void
    ) -> DiscoveryBrowseHandle {
        BonjourScan.browseContinuously(serviceType: serviceType, txtKeys: txtKeys, onUpdate: onUpdate) { name, host, txt in
            let server = makeServer(name: name, host: host, txt: txt)
            return (server.id, server)
        }
    }

    static func makeServer(name: String, host: String, txt: [String: String]) -> DiscoveredServer {
        DiscoveredServer(
            name: name.isEmpty ? host : name,
            ip: host,
            udpPort: Int(txt["udp"] ?? "") ?? 9876,
            pairPort: Int(txt["pair"] ?? "") ?? 9443,
            httpPort: Int(txt["http"] ?? "") ?? 9443,
            machineId: txt["mid"] ?? "",
            macAddress: normalizeMacAddress(txt["mac"]),
            source: .mdns
        )
    }
}
