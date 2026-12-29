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

    private static let forbiddenCharacters = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "/?#@"))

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

    private static func parseBracketedIpv6(_ trimmed: String) -> Result<ParsedCustomAddress, CustomAddressError> {
        guard trimmed.hasPrefix("["), let closeIndex = trimmed.firstIndex(of: "]") else { return .failure(.invalidHost) }
        let host = String(trimmed[trimmed.index(after: trimmed.startIndex) ..< closeIndex])
        guard isValidIpv6Literal(host) else { return .failure(.invalidHost) }
        let suffix = String(trimmed[trimmed.index(after: closeIndex)...])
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
        if let lastColon = trimmed.lastIndex(of: ":") {
            let candidateHost = String(trimmed[..<lastColon])
            let portSuffix = String(trimmed[trimmed.index(after: lastColon)...])
            if isValidIpv6Literal(candidateHost), !portSuffix.isEmpty, portSuffix.allSatisfy({ $0.isASCII && $0.isNumber }) {
                return .failure(.unbracketedIpv6Port)
            }
        }
        return .failure(.invalidHost)
    }

    private static func parseSingleColon(_ trimmed: String) -> Result<ParsedCustomAddress, CustomAddressError> {
        let parts = trimmed.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
        let host = String(parts[0])
        guard isValidIpv4OrHostname(host) else { return .failure(.invalidHost) }
        guard let port = parsePortNumber(String(parts[1])) else { return .failure(.invalidPort) }
        return .success(ParsedCustomAddress(host: host, port: port, isIpv6: false))
    }

    private static func parsePortNumber(_ text: String) -> Int? {
        guard !text.isEmpty, text.allSatisfy({ $0.isASCII && $0.isNumber }),
              let value = Int(text), (1 ... 65535).contains(value) else { return nil }
        return value
    }

    /// Validates an RFC 3986 IPv6 literal via `Foundation.URLComponents`, allowing an optional `%zone` suffix.
    private static func isValidIpv6Literal(_ host: String) -> Bool {
        let base = host.split(separator: "%", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? host
        guard !base.isEmpty, base.contains(":"), !base.contains("["), !base.contains("]"),
              let components = URLComponents(string: "https://[\(base)]"),
              components.host != nil else { return false }
        return true
    }

    private static func isValidIpv4OrHostname(_ host: String) -> Bool {
        guard !host.isEmpty, host.count <= 253, !host.hasSuffix(".") else { return false }
        let labels = host.split(separator: ".", omittingEmptySubsequences: false)
        guard !labels.isEmpty else { return false }
        if labels.allSatisfy({ !$0.isEmpty && $0.allSatisfy { $0.isASCII && $0.isNumber } }) {
            return labels.count == 4 && labels.allSatisfy { octet in
                octet.count <= 3 && (octet.count == 1 || octet.first != "0") && (Int(octet).map { (0 ... 255).contains($0) } ?? false)
            }
        }
        return labels.allSatisfy { label in
            guard !label.isEmpty, label.count <= 63,
                  let first = label.first, let last = label.last,
                  isAsciiAlphaNumeric(first), isAsciiAlphaNumeric(last) else { return false }
            return label.allSatisfy { isAsciiAlphaNumeric($0) || $0 == "-" }
        }
    }

    private static func isAsciiAlphaNumeric(_ ch: Character) -> Bool {
        ch.isASCII && (ch.isLetter || ch.isNumber)
    }
}

/// Strictly validates and normalizes a MAC address (`AA:BB:CC:DD:EE:FF`,
/// `AA-BB-CC-DD-EE-FF`, or 12 hex digits) to uppercase colon-separated form,
/// rejecting garbage characters, mixed separators, all-zero, and broadcast (`FF:…:FF`).
public func normalizeMacAddress(_ raw: String?) -> String? {
    guard let raw else { return nil }
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    let pattern = #/^(?:[0-9A-Fa-f]{2}:){5}[0-9A-Fa-f]{2}$|^(?:[0-9A-Fa-f]{2}-){5}[0-9A-Fa-f]{2}$|^[0-9A-Fa-f]{12}$/#
    guard trimmed.wholeMatch(of: pattern) != nil else { return nil }
    let hex = trimmed.replacingOccurrences(of: ":", with: "").replacingOccurrences(of: "-", with: "").uppercased()
    guard hex != "000000000000", hex != "FFFFFFFFFFFF" else { return nil }
    return stride(from: 0, to: 12, by: 2).map { offset -> String in
        let start = hex.index(hex.startIndex, offsetBy: offset)
        return String(hex[start ..< hex.index(start, offsetBy: 2)])
    }.joined(separator: ":")
}
