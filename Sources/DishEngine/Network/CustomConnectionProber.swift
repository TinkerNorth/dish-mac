// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.
//
// < 800 ms parallel multi-protocol custom connection auto-prober (D-98):
// - Explicit port probes the single matching protocol (`47989`/`47984` -> Moonlight,
//   `8765` or explicit non-GameStream port -> Satellite).
// - Omitted port fires Satellite (`/api/host` + `/api/server/capabilities`),
//   GameStream (`:47989/serverinfo`), and Punktfunk mDNS cache concurrently
//   under an 800 ms LAN deadline (2500 ms WAN/VPN), ranking:
//   Satellite > Punktfunk > Apollo/Vibepollo > Sunshine/Wolf.

import DishCore
import Foundation

/// Winner chosen by parallel custom-connection auto-probing.
enum AutoProbeMatch: Equatable, Sendable {
    case satellite(host: String, controlPort: Int, udpPort: Int)
    case moonlight(host: String, httpPort: UInt16, vendor: MoonlightVendorKind)
}

/// Pure port classification + LAN/WAN deadline policy for D-98 auto-probe.
enum CustomConnectionAutoProbePolicy {
    static let lanTimeoutNs: UInt64 = 800_000_000
    static let wanTimeoutNs: UInt64 = 2_500_000_000

    /// True for RFC 1918, RFC 6598 CGNAT/Tailscale (`100.64.0.0/10`), link-local,
    /// loopback, and `.local` hostnames.
    static func isLikelyLanHost(_ host: String) -> Bool {
        let lower = host.lowercased()
        if lower == "localhost" || lower.hasSuffix(".local") || lower.hasPrefix("127.") {
            return true
        }
        if lower.hasPrefix("192.168.") || lower.hasPrefix("10.") || lower.hasPrefix("169.254.") {
            return true
        }
        if lower.hasPrefix("172.") {
            let parts = lower.split(separator: ".")
            if parts.count >= 2, let second = Int(parts[1]), (16 ... 31).contains(second) {
                return true
            }
        }
        return false
    }

    static func timeoutNs(for host: String) -> UInt64 {
        isLikelyLanHost(host) ? lanTimeoutNs : wanTimeoutNs
    }

    /// When a user explicitly supplies a port (`host:port`), classify the single
    /// protocol to probe rather than fanning out.
    static func singleProtocolForExplicitPort(_ port: Int) -> HostProtocolSelection? {
        switch port {
        case Int(MoonlightProtocol.httpPort), Int(MoonlightProtocol.httpsPort), 47990:
            .moonlight
        case CustomConnectionAddressParser.defaultSatelliteControlPort:
            .satellite
        default:
            nil
        }
    }

    /// Priority rank (lower wins): Satellite > Punktfunk > Apollo/Vibepollo > Sunshine/Wolf.
    static func rank(of match: AutoProbeMatch) -> Int {
        switch match {
        case .satellite:
            0
        case let .moonlight(_, _, vendor):
            switch vendor {
            case .punktfunk: 1
            case .apollo, .vibepollo: 2
            case .sunshine, .wolf, .moonlightHost: 3
            }
        }
    }

    /// Selects the highest-priority winner from all parallel probe outcomes.
    static func chooseWinner(from matches: [AutoProbeMatch]) -> AutoProbeMatch? {
        matches.min { rank(of: $0) < rank(of: $1) }
    }
}
