// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import Foundation

/// Moonlight hosts on the LAN: Sunshine, Apollo and Wolf advertise
/// `_nvstream._tcp`. The SRV port is not the HTTP port, so it is ignored
/// and the documented defaults stand until /serverinfo names the real ones.
/// A typed address is the fallback for a host that advertises nothing.
enum MoonlightDiscovery {
    /// The trailing dot is required by `NWBrowser`.
    static let serviceType = MoonlightProtocol.bonjourType + "."
    static let defaultTimeoutMs = 4000

    static func discover(timeoutMs: Int = defaultTimeoutMs) async -> [MoonlightHost] {
        await discoverOutcome(timeoutMs: timeoutMs).found
    }

    static func discoverOutcome(timeoutMs: Int = defaultTimeoutMs) async -> BonjourScan.Outcome<MoonlightHost> {
        async let mdns = BonjourScan.discover(serviceType: serviceType, txtKeys: [], timeoutMs: timeoutMs) { name, host, _ in
            let found = MoonlightHost(name: name.isEmpty ? host : name, address: host)
            return (found.id, found)
        }
        async let refused = LocalNetworkProbe.isDenied()
        let (outcome, gatewayDenied) = await (mdns, refused)
        return BonjourScan.Outcome(found: outcome.found, localNetworkDenied: outcome.localNetworkDenied || gatewayDenied)
    }

    static func browseContinuously(
        onUpdate: @escaping @Sendable ([MoonlightHost], Bool) -> Void
    ) -> DiscoveryBrowseHandle {
        BonjourScan.browseContinuously(serviceType: serviceType, txtKeys: [], onUpdate: onUpdate) { name, host, _ in
            let found = MoonlightHost(name: name.isEmpty ? host : name, address: host)
            return (found.id, found)
        }
    }
}
