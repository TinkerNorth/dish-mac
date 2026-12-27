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

    public static func parse(_ rawInput: String) -> Result<ParsedCustomAddress, CustomAddressError> {
        let trimmed = rawInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return .failure(.empty) }
        guard !trimmed.contains("://"),
              trimmed.rangeOfCharacter(from: .whitespacesAndNewlines) == nil else
        {
            return .failure(.invalidHost)
        }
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
        if trimmed.isEmpty {
            return defaultSatelliteUdpPort
        }
        return parsePortNumber(trimmed)
    }

    private static func parseBracketedIpv6(_ trimmed: String) -> Result<ParsedCustomAddress, CustomAddressError> {
        guard trimmed.hasPrefix("["),
              let closeIndex = trimmed.firstIndex(of: "]") else
        {
            return .failure(.invalidHost)
        }
        let host = String(trimmed[trimmed.index(after: trimmed.startIndex) ..< closeIndex])
        guard isValidIpv6Literal(host) else { return .failure(.invalidHost) }
        let suffix = String(trimmed[trimmed.index(after: closeIndex)...])
        if suffix.isEmpty {
            return .success(ParsedCustomAddress(host: host, port: nil, isIpv6: true))
        }
        guard suffix.hasPrefix(":") else { return .failure(.invalidHost) }
        let portString = String(suffix.dropFirst())
        guard let port = parsePortNumber(portString) else { return .failure(.invalidPort) }
        return .success(ParsedCustomAddress(host: host, port: port, isIpv6: true))
    }

    private static func parseUnbracketedIpv6(_ trimmed: String) -> Result<ParsedCustomAddress, CustomAddressError> {
        if isValidIpv6Literal(trimmed) {
            return .success(ParsedCustomAddress(host: trimmed, port: nil, isIpv6: true))
        }
        if let lastColon = trimmed.lastIndex(of: ":") {
            let candidateHost = String(trimmed[..<lastColon])
            let portSuffix = String(trimmed[trimmed.index(after: lastColon)...])
            if isValidIpv6Literal(candidateHost),
               !portSuffix.isEmpty,
               portSuffix.allSatisfy(\.isASCII),
               portSuffix.allSatisfy(\.isNumber)
            {
                return .failure(.unbracketedIpv6Port)
            }
        }
        return .failure(.invalidHost)
    }

    private static func parseSingleColon(_ trimmed: String) -> Result<ParsedCustomAddress, CustomAddressError> {
        let parts = trimmed.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
        let host = String(parts[0])
        let portString = String(parts[1])
        guard isValidIpv4OrHostname(host) else { return .failure(.invalidHost) }
        guard let port = parsePortNumber(portString) else { return .failure(.invalidPort) }
        return .success(ParsedCustomAddress(host: host, port: port, isIpv6: false))
    }

    private static func parsePortNumber(_ text: String) -> Int? {
        guard !text.isEmpty, text.allSatisfy(\.isASCII), text.allSatisfy(\.isNumber),
              let value = Int(text), (1 ... 65535).contains(value) else
        {
            return nil
        }
        return value
    }

    private static func isValidIpv4Literal(_ host: String) -> Bool {
        let parts = host.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 4 else { return false }
        return parts.allSatisfy { octet in
            guard !octet.isEmpty, octet.count <= 3,
                  octet.allSatisfy(\.isASCII), octet.allSatisfy(\.isNumber),
                  let num = Int(octet), (0 ... 255).contains(num) else
            {
                return false
            }
            return octet.count == 1 || octet.first != "0"
        }
    }

    private static func isValidIpv6Literal(_ host: String) -> Bool {
        let base = host.split(separator: "%", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? host
        guard !base.isEmpty, base.contains(":") else { return false }
        let doubles = base.components(separatedBy: "::")
        guard doubles.count <= 2 else { return false }
        if doubles.count == 2 {
            let left = doubles[0].isEmpty ? [] : doubles[0].split(separator: ":", omittingEmptySubsequences: false)
            let right = doubles[1].isEmpty ? [] : doubles[1].split(separator: ":", omittingEmptySubsequences: false)
            return isValidIpv6Groups(left, allowTrailingIpv4: right.isEmpty)
                && isValidIpv6Groups(right, allowTrailingIpv4: true)
                && (ipv6HextetCount(left) + ipv6HextetCount(right)) < 8
        }
        let groups = base.split(separator: ":", omittingEmptySubsequences: false)
        return isValidIpv6Groups(groups, allowTrailingIpv4: true) && ipv6HextetCount(groups) == 8
    }

    private static func isValidIpv6Groups(_ groups: [Substring], allowTrailingIpv4: Bool) -> Bool {
        for (index, group) in groups.enumerated() {
            let isLast = index == groups.count - 1
            if isLast, allowTrailingIpv4, group.contains(".") {
                return isValidIpv4Literal(String(group))
            }
            guard (1 ... 4).contains(group.count), group.allSatisfy(isHexDigit) else { return false }
        }
        return true
    }

    private static func ipv6HextetCount(_ groups: [Substring]) -> Int {
        guard let last = groups.last, last.contains(".") else { return groups.count }
        return groups.count + 1
    }

    private static func isHexDigit(_ ch: Character) -> Bool {
        ch.isASCII && ch.isHexDigit
    }

    private static func isValidIpv4OrHostname(_ host: String) -> Bool {
        if isValidIpv4Literal(host) {
            return true
        }
        return isValidHostname(host)
    }

    private static func isValidHostname(_ host: String) -> Bool {
        guard !host.isEmpty, host.count <= 253, !host.hasSuffix(".") else { return false }
        let labels = host.split(separator: ".", omittingEmptySubsequences: false)
        return !labels.isEmpty && labels.allSatisfy(isValidHostLabel)
    }

    private static func isValidHostLabel(_ label: Substring) -> Bool {
        guard !label.isEmpty, label.count <= 63,
              let first = label.first, let last = label.last,
              isAsciiAlphaNumeric(first), isAsciiAlphaNumeric(last) else
        {
            return false
        }
        return label.allSatisfy { isAsciiAlphaNumeric($0) || $0 == "-" }
    }

    private static func isAsciiAlphaNumeric(_ ch: Character) -> Bool {
        ch.isASCII && (ch.isLetter || ch.isNumber)
    }
}
