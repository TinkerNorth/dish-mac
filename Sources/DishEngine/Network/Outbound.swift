// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.
//
// The doors every request of Dish's leaves by; no connection is configured
// anywhere else (`OutboundRulesTests`). A Satellite or a Moonlight host is on
// the person's own network: Dish goes straight to it, whatever proxy this Mac
// uses for the internet, and one budget covers the connect, the handshake and
// every byte of the answer. The internet is asked for two published files, by
// a request that says nothing about the person who sends it.

import Foundation
import Network

enum Outbound {
    /// How long a request to a host may take in all, unless its caller has less time.
    static let hostBudget: TimeInterval = 5

    /// To a Satellite's HTTPS routes, its certificate judged by `pins`. The resource timeout is the
    /// budget; the request timeout starts again with every byte that arrives.
    static func satelliteSession(budget: TimeInterval, pins: @escaping PinVerifier) -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = budget
        configuration.timeoutIntervalForResource = budget
        configuration.waitsForConnectivity = false
        configuration.connectionProxyDictionary = [:]
        return URLSession(configuration: configuration, delegate: TofuPinningDelegate(verifier: pins), delegateQueue: nil)
    }

    /// To a host's own socket. A request on it has its budget from `HostExchange`.
    static func hostConnection(to endpoint: NWEndpoint, using parameters: NWParameters) -> NWConnection {
        parameters.setPrivacyContext(straight())
        return NWConnection(to: endpoint, using: parameters)
    }

    /// A connection with proxies of its own is spared the system's, and this one's serves no host there
    /// is. `preferNoProxies` is not enough: macOS 26.7 follows a proxy file to a SOCKS proxy all the same.
    static func straight() -> NWParameters.PrivacyContext {
        var nobodys = ProxyConfiguration(socksv5Proxy: .hostPort(host: "127.0.0.1", port: 1))
        nobodys.matchDomains = ["host.invalid"]
        let context = NWParameters.PrivacyContext(description: "dish.host")
        context.proxyConfigurations = [nobodys]
        return context
    }

    /// To a published file: no cookie, no cache, one language for every Mac. A gap of 15 seconds
    /// ends a request, and so does a whole minute, so a server that trickles cannot hold a check open.
    static func internetSession() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.httpCookieAcceptPolicy = .never
        configuration.httpShouldSetCookies = false
        configuration.httpAdditionalHeaders = ["Accept-Language": "*"]
        configuration.timeoutIntervalForRequest = 15
        configuration.timeoutIntervalForResource = 60
        configuration.waitsForConnectivity = false
        return URLSession(configuration: configuration)
    }
}
