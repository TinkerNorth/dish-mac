// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Foundation

/// Transport protocol picked in the unified Custom connection flow (D-83, D-98).
public enum CustomConnectionProtocol: String, CaseIterable, Equatable, Sendable {
    case auto
    case satellite
    case moonlight
    case punktfunk
}

/// A parsed `host[:port]` target from Custom connection entry.
public struct ParsedCustomAddress: Equatable, Sendable {
    public let host: String
    public let port: Int?
    public let isIpv6: Bool

    public init(host: String, port: Int?, isIpv6: Bool) {
        self.host = host
        self.port = port
        self.isIpv6 = isIpv6
    }

    /// Formats the host and port, bracketing IPv6 literals when a port is present.
    public func formattedHost(defaultPort: Int) -> String {
        let resolvedPort = port ?? defaultPort
        return isIpv6 ? "[\(host)]:\(resolvedPort)" : "\(host):\(resolvedPort)"
    }
}

/// Pure validation reasons emitted before any network probe runs.
public enum CustomAddressError: Error, Equatable, Sendable {
    case empty
    case unbracketedIpv6Port
    case invalidPort
    case invalidHost
    case ipv6Unsupported
}

/// Validates and splits `host[:port]` entries supporting IPv4, hostnames, bare
/// IPv6 literals, and bracketed `[ipv6]:port` targets (pairing-and-address §Custom connection).
public enum CustomConnectionAddressParser {

    public static let defaultSatelliteControlPort = 9443
    public static let defaultSatelliteUdpPort = 9876
    public static let defaultMoonlightPort = Int(MoonlightProtocol.httpPort)

    private static let forbiddenCharacters = CharacterSet.whitespacesAndNewlines
        .union(.controlCharacters)
        .union(CharacterSet(charactersIn: "/?#@"))

    public static func parse(_ rawInput: String) -> Result<ParsedCustomAddress, CustomAddressError> {
        let trimmed = rawInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return .failure(.empty) }
        guard trimmed.rangeOfCharacter(from: forbiddenCharacters) == nil else { return .failure(.invalidHost) }
        if trimmed.hasPrefix("[") || trimmed.contains("]") {
            return parseBracketedIpv6(trimmed)
        }
        let colonCount = trimmed.count(where: { $0 == ":" })
        if colonCount >= 2 {
            return parseUnbracketedIpv6(trimmed)
        }
        if colonCount == 1 {
            return parseSingleColon(trimmed)
        }
        guard isValidIpv4OrHostname(trimmed) else { return .failure(.invalidHost) }
        return .success(ParsedCustomAddress(host: trimmed, port: nil, isIpv6: false))
    }

    public static func parseUdpPort(_ rawInput: String) -> Int? {
        let trimmed = rawInput.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? defaultSatelliteUdpPort : parsePortNumber(trimmed)
    }

    /// Formats a host literal for URI authorities (`Host:`, RTSP, `URLComponents`),
    /// bracketing bare IPv6 literals per RFC 3986.
    public static func uriHost(_ host: String) -> String {
        host.contains(":") && !host.hasPrefix("[") ? "[\(host)]" : host
    }

    /// Builds an endpoint `URL` via `Foundation.URLComponents`, bracketing bare IPv6
    /// literals and rejecting host strings that attempt path/query/user smuggling.
    public static func endpointURL(
        scheme: String = "https",
        host: String,
        port: Int,
        path: String = "",
        queryItems: [URLQueryItem]? = nil
    ) -> URL? {
        guard !host.isEmpty, (1 ... 65535).contains(port),
              var comps = URLComponents(string: "\(scheme)://\(uriHost(host)):\(port)"),
              comps.path.isEmpty, comps.query == nil, comps.fragment == nil, comps.user == nil else { return nil }
        if !path.isEmpty, queryItems == nil {
            guard let rel = URLComponents(string: path), rel.scheme == nil, rel.host == nil else { return nil }
            (comps.percentEncodedPath, comps.percentEncodedQuery) = (rel.percentEncodedPath, rel.percentEncodedQuery)
            return comps.url
        }
        if !path.isEmpty {
            comps.path = path
        }
        comps.queryItems = queryItems
        return comps.url
    }

    private static func parseBracketedIpv6(_ trimmed: String) -> Result<ParsedCustomAddress, CustomAddressError> {
        guard trimmed.hasPrefix("["), let closeIndex = trimmed.firstIndex(of: "]") else { return .failure(.invalidHost) }
        let host = String(trimmed[trimmed.index(after: trimmed.startIndex) ..< closeIndex])
        guard isValidIpv6Literal(host) else { return .failure(.invalidHost) }
        let suffix = trimmed[trimmed.index(after: closeIndex)...]
        if suffix.isEmpty {
            return .success(ParsedCustomAddress(host: host, port: nil, isIpv6: true))
        }
        guard suffix.hasPrefix(":") else { return .failure(.invalidHost) }
        guard let port = parsePortNumber(String(suffix.dropFirst())) else { return .failure(.invalidPort) }
        return .success(ParsedCustomAddress(host: host, port: port, isIpv6: true))
    }

    private static func parseUnbracketedIpv6(_ trimmed: String) -> Result<ParsedCustomAddress, CustomAddressError> {
        if isValidIpv6Literal(trimmed) {
            return .success(ParsedCustomAddress(host: trimmed, port: nil, isIpv6: true))
        }
        if let lastColon = trimmed.lastIndex(of: ":"),
           isValidIpv6Literal(String(trimmed[..<lastColon])),
           trimmed[trimmed.index(after: lastColon)...].wholeMatch(of: #/^[0-9]+$/#) != nil
        {
            return .failure(.unbracketedIpv6Port)
        }
        return .failure(.invalidHost)
    }

    private static func parseSingleColon(_ trimmed: String) -> Result<ParsedCustomAddress, CustomAddressError> {
        let parts = trimmed.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
        guard isValidIpv4OrHostname(String(parts[0])) else { return .failure(.invalidHost) }
        guard let port = parsePortNumber(String(parts[1])) else { return .failure(.invalidPort) }
        return .success(ParsedCustomAddress(host: String(parts[0]), port: port, isIpv6: false))
    }

    private static func parsePortNumber(_ text: String) -> Int? {
        guard !text.isEmpty, text.allSatisfy({ $0.isASCII && $0.isNumber }),
              let value = Int(text), (1 ... 65535).contains(value) else { return nil }
        return value
    }

    /// Validates an RFC 4291 IPv6 literal (with optional `%zone` suffix) and confirms
    /// `Foundation.URLComponents` accepts it as an RFC 3986 IP-literal.
    private static func isValidIpv6Literal(_ host: String) -> Bool {
        let zoneSplit = host.split(separator: "%", maxSplits: 1, omittingEmptySubsequences: false)
        if zoneSplit.count == 2 {
            guard zoneSplit[1].wholeMatch(of: #/^[A-Za-z0-9._-]+$/#) != nil else { return false }
        }
        let base = zoneSplit[0]
        let halves = String(base).components(separatedBy: "::")
        guard base.contains(":"), halves.count <= 2,
              URLComponents(string: "https://[\(base)]")?.host != nil else { return false }
        let sides = halves.map { $0.isEmpty ? [] : $0.split(separator: ":", omittingEmptySubsequences: false) }
        guard let leftCount = ipv6SideWeight(sides[0], allowIpv4: halves.count == 1),
              let rightCount = ipv6SideWeight(sides.count == 2 ? sides[1] : [], allowIpv4: true) else { return false }
        return halves.count == 2 ? (leftCount + rightCount) < 8 : leftCount == 8
    }

    private static func ipv6SideWeight(_ groups: [Substring], allowIpv4: Bool) -> Int? {
        var total = 0
        for (idx, group) in groups.enumerated() {
            if idx == groups.count - 1, allowIpv4, group.contains(".") {
                guard isValidIpv4(group) else { return nil }
                total += 2
            } else if group.wholeMatch(of: #/^[0-9A-Fa-f]{1,4}$/#) != nil {
                total += 1
            } else {
                return nil
            }
        }
        return total
    }

    private static func isValidIpv4(_ text: Substring) -> Bool {
        let pattern = #/^(?:25[0-5]|2[0-4][0-9]|1[0-9]{2}|[1-9]?[0-9])(?:\.(?:25[0-5]|2[0-4][0-9]|1[0-9]{2}|[1-9]?[0-9])){3}$/#
        return text.wholeMatch(of: pattern) != nil
    }

    private static func isValidIpv4OrHostname(_ host: String) -> Bool {
        guard !host.isEmpty, host.count <= 253, !host.hasSuffix(".") else { return false }
        let labels = host.split(separator: ".", omittingEmptySubsequences: false)
        // Reject decimal/octal/hex numeric IPv4 spellings (e.g. `0177.0.0.1`, `0x7f000001`, `0x7f.0.0.1`)
        // that `inet_aton`/`getaddrinfo` would interpret as alternate IPv4 literals.
        if labels.allSatisfy({ $0.wholeMatch(of: #/^(?:0[xX][0-9A-Fa-f]+|[0-9]+)$/#) != nil }) {
            return isValidIpv4(host[...])
        }
        return !labels.isEmpty && labels.allSatisfy { $0.wholeMatch(of: #/^[A-Za-z0-9](?:[A-Za-z0-9-]{0,61}[A-Za-z0-9])?$/#) != nil }
    }
}

/// Strictly validates and normalizes a MAC address (`AA:BB:CC:DD:EE:FF`,
/// `AA-BB-CC-DD-EE-FF`, or 12 hex digits) to uppercase colon-separated form,
/// rejecting garbage characters, mixed separators, all-zero, and broadcast (`FF:…:FF`).
public func normalizeMacAddress(_ raw: String?) -> String? {
    guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines) else { return nil }
    let pattern = #/^(?:[0-9A-Fa-f]{2}:){5}[0-9A-Fa-f]{2}$|^(?:[0-9A-Fa-f]{2}-){5}[0-9A-Fa-f]{2}$|^[0-9A-Fa-f]{12}$/#
    guard trimmed.wholeMatch(of: pattern) != nil else { return nil }
    let hex = trimmed.replacingOccurrences(of: ":", with: "").replacingOccurrences(of: "-", with: "").uppercased()
    guard hex != "000000000000", hex != "FFFFFFFFFFFF" else { return nil }
    return stride(from: 0, to: 12, by: 2).map { String(hex.dropFirst($0).prefix(2)) }.joined(separator: ":")
}
