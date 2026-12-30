// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import Foundation

/// Moonlight / Sunshine / Apollo / Vibepollo / Wolf (`_nvstream._tcp`) and
/// Punktfunk (`_punktfunk._udp`) hosts on the LAN.
enum MoonlightDiscovery {
    /// The trailing dot is required by `NWBrowser`.
    static let serviceType = MoonlightProtocol.bonjourType + "."
    static let defaultTimeoutMs = 4000

    static func discover(timeoutMs: Int = defaultTimeoutMs) async -> [MoonlightHost] {
        await discoverOutcome(timeoutMs: timeoutMs).found
    }

    static func discoverOutcome(timeoutMs: Int = defaultTimeoutMs) async -> BonjourScan.Outcome<MoonlightHost> {
        async let nvstream = BonjourScan.discover(serviceType: serviceType, txtKeys: ["mac"], timeoutMs: timeoutMs) { name, host, txt in
            let found = MoonlightHost(
                name: name.isEmpty ? host : name,
                address: host,
                macAddress: normalizeMacAddress(txt["mac"])
            )
            return (found.id, found)
        }
        async let punktfunk = PunktfunkDiscovery.discoverOutcome(timeoutMs: timeoutMs)
        async let refused = LocalNetworkProbe.isDenied(gateway: LocalNetworkProbe.defaultGateway())
        let (nvOutcome, pfOutcome, gatewayDenied) = await (nvstream, punktfunk, refused)
        let merged = mergeHosts(nvstream: nvOutcome.found, punktfunk: pfOutcome.found)
        return BonjourScan.Outcome(
            found: merged,
            localNetworkDenied: nvOutcome.localNetworkDenied || pfOutcome.localNetworkDenied || gatewayDenied
        )
    }

    static func browseContinuously(
        onUpdate: @escaping @Sendable ([MoonlightHost], Bool) -> Void
    ) -> DiscoveryBrowseHandle {
        let state = TrackedLock(ContinuousState(), "moonlight.discoveryMerge")
        let nvHandle = BonjourScan.browseContinuously(
            serviceType: serviceType,
            txtKeys: ["mac"],
            onUpdate: { hosts, denied in
                let merged = state.withLock { current -> ([MoonlightHost], Bool) in
                    current.nvstream = hosts
                    current.nvDenied = denied
                    return (mergeHosts(nvstream: current.nvstream, punktfunk: current.punktfunk), current.nvDenied || current.pfDenied)
                }
                onUpdate(merged.0, merged.1)
            },
            make: { name, host, txt in
                let found = MoonlightHost(
                    name: name.isEmpty ? host : name,
                    address: host,
                    macAddress: normalizeMacAddress(txt["mac"])
                )
                return (found.id, found)
            }
        )
        let pfHandle = PunktfunkDiscovery.browseContinuously { hosts, denied in
            let merged = state.withLock { current -> ([MoonlightHost], Bool) in
                current.punktfunk = hosts
                current.pfDenied = denied
                return (mergeHosts(nvstream: current.nvstream, punktfunk: current.punktfunk), current.nvDenied || current.pfDenied)
            }
            onUpdate(merged.0, merged.1)
        }
        return DiscoveryBrowseHandle {
            nvHandle.cancel()
            pfHandle.cancel()
        }
    }

    private struct ContinuousState: Sendable {
        var nvstream: [MoonlightHost] = []
        var punktfunk: [MoonlightHost] = []
        var nvDenied = false
        var pfDenied = false
    }

    /// Merges `_nvstream._tcp` and `_punktfunk._udp` discoveries on the same IP,
    /// preferring Punktfunk metadata when a host advertises both.
    static func mergeHosts(nvstream: [MoonlightHost], punktfunk: [MoonlightHost]) -> [MoonlightHost] {
        var byId: [String: MoonlightHost] = [:]
        for host in nvstream {
            byId[host.id] = host
        }
        for pf in punktfunk {
            if let existing = byId[pf.id] {
                var merged = pf
                if merged.macAddress == nil {
                    merged.macAddress = existing.macAddress
                }
                if merged.name == merged.address, existing.name != existing.address {
                    merged.name = existing.name
                }
                byId[pf.id] = merged
            } else {
                byId[pf.id] = pf
            }
        }
        return byId.values.sorted { ($0.name, $0.id) < ($1.name, $1.id) }
    }
}
