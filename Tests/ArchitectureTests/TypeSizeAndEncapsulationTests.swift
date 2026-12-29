// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Foundation
import XCTest

/// Mechanically eliminates SwiftLint's extension-split god-class loophole:
/// 1. Aggregate per-type declaration LOC cap (`<= 750` stateful class/actor; `<= 1,000` stateless).
/// 2. Max files per stateful class/actor (`<= 2` non-RT; `<= 4` documented RT hot-path ceiling).
/// 3. Stored instance property cap (`<= 18` non-RT; `<= 25` RT hot-path).
/// 4. Cross-extension mutable stored `var` cap (`<= 4` on multi-file stateful classes).
/// 5. Domain-named source files only (zero `+D\d+`, `+Round\d+`, `+Dish\d+`, `+Phase\d+`).
final class TypeSizeAndEncapsulationTests: XCTestCase {

    private static let exemptTypes: Set = ["L10n", "DishTokens"]
    private static let rtHotPathClasses: Set = [
        "SatelliteClient",
        "EnetClient",
        "VideoToolboxDecoder",
        "ScreenAudioPlayer",
        "MoonlightControlSession",
        "MoonlightVideoReceiver",
        "SatelliteSendQueue",
        "HidPadLane",
        "SlotAudio",
        "PadFeed",
        "SlabPartialFrame",
        "ScreenMediaSession"
    ]

    /// Wave-0 shrinking ratchets — burn strictly down to `[]` by Wave 5.
    private static let locRatchet: Set = [
        "AppModel",
        "GameControllerInput",
        "HTTPClient",
        "InputPaths",
        "MoonlightConnectionManager",
        "SatelliteClient",
        "ScreenCoordinator",
        "ScreenMediaSession",
        "WifiConnection",
        "WifiConnectionManager"
    ]

    private static let fileSpanRatchet: Set = [
        "AppModel",
        "ConnectionHub",
        "ConnectionStore",
        "GameControllerInput",
        "HTTPClient",
        "InputPaths",
        "MoonlightConnectionManager",
        "SatelliteClient",
        "ScreenCoordinator",
        "ScreenMediaSession",
        "WifiConnection",
        "WifiConnectionManager"
    ]

    private static let storedPropRatchet: Set = [
        "AppModel",
        "HidPadLane",
        "InputPaths",
        "MoonlightConnectionManager",
        "MoonlightControlSession",
        "PlayWindowAnchorView",
        "SatelliteClient",
        "ScreenAudioPlayer",
        "ScreenCoordinator",
        "ScreenMediaSession",
        "SlotAudio",
        "WifiConnection",
        "WifiConnectionManager"
    ]

    private static let crossExtMutableRatchet: Set = [
        "AppModel",
        "EnetClient",
        "GameControllerInput",
        "InputPaths",
        "MoonlightConnectionManager",
        "PlayWindowAnchorView",
        "ScreenCoordinator",
        "ScreenMediaSession",
        "VideoToolboxDecoder",
        "WifiConnection",
        "WifiConnectionManager"
    ]

    func testAggregateTypeLocAndFileSpanStayWithinBudgets() throws {
        let metrics = try SwiftTypeMetricsScanner.scan(files: RepoFiles.swiftFiles(under: "Sources"))
        var overLoc: Set<String> = []
        var overFiles: Set<String> = []
        for (name, stat) in metrics where !Self.exemptTypes.contains(name) {
            guard let kind = stat.kind else { continue }
            let isStateful = kind == "class" || kind == "actor"
            let locCap = isStateful ? 750 : 1000
            if stat.totalLoc > locCap {
                overLoc.insert(name)
            }
            if isStateful {
                let fileCap = Self.rtHotPathClasses.contains(name) ? 4 : 2
                if stat.files.count > fileCap {
                    overFiles.insert(name)
                }
            }
        }
        XCTAssertEqual(overLoc.subtracting(Self.locRatchet).sorted(), [], "Type aggregate LOC exceeds cap")
        XCTAssertEqual(Self.locRatchet.subtracting(overLoc).sorted(), [], "Tighten locRatchet")
        XCTAssertEqual(overFiles.subtracting(Self.fileSpanRatchet).sorted(), [], "Stateful type spans too many files")
        XCTAssertEqual(Self.fileSpanRatchet.subtracting(overFiles).sorted(), [], "Tighten fileSpanRatchet")
    }

    func testStoredPropertiesAndCrossExtensionMutabilityStayWithinBudgets() throws {
        let metrics = try SwiftTypeMetricsScanner.scan(files: RepoFiles.swiftFiles(under: "Sources"))
        var overProps: Set<String> = []
        var overCrossExt: Set<String> = []
        for (name, stat) in metrics where !Self.exemptTypes.contains(name) {
            guard stat.kind == "class" || stat.kind == "actor" else { continue }
            let propCap = Self.rtHotPathClasses.contains(name) ? 25 : 18
            if stat.storedProps > propCap {
                overProps.insert(name)
            }
            if stat.files.count > 1, stat.nonPrivateMutableVars > 4 {
                overCrossExt.insert(name)
            }
        }
        XCTAssertEqual(overProps.subtracting(Self.storedPropRatchet).sorted(), [], "Stored instance properties exceed cap")
        XCTAssertEqual(Self.storedPropRatchet.subtracting(overProps).sorted(), [], "Tighten storedPropRatchet")
        XCTAssertEqual(overCrossExt.subtracting(Self.crossExtMutableRatchet).sorted(), [], "Multi-file mutable state exceeds 4")
        XCTAssertEqual(Self.crossExtMutableRatchet.subtracting(overCrossExt).sorted(), [], "Tighten crossExtMutableRatchet")
    }

    func testSourceFilesUseDomainNamesNotTicketOrRoundNames() throws {
        let regex = try NSRegularExpression(pattern: #"(\+D\d+|\+Round\d+|\+Dish\d+|\+Phase\d+)"#)
        let offenders = RepoFiles.swiftFiles(under: "Sources").filter { path in
            regex.firstMatch(in: path, range: NSRange(path.startIndex..., in: path)) != nil
        }
        XCTAssertEqual(offenders, [], "Rename ticket/round-numbered source files to domain names")
    }
}

private struct SwiftTypeMetrics {
    var kind: String?
    var files: Set<String> = []
    var totalLoc = 0
    var storedProps = 0
    var nonPrivateMutableVars = 0
}

private enum SwiftTypeMetricsScanner {

    private static let declPattern = #"^[ \t]*(?:(?:public|package|internal|private|fileprivate|final|open|indirect|nonisolated)\s+)*"#
        + #"(class|struct|enum|actor|extension)\s+([A-Z]\w*)\b"#
    private static let propPattern = #"^(?:@\w+(?:\([^)]*\))?\s+)*(?:(public|package|internal|private|fileprivate)\s+)?"#
        + #"(?:(?:private|internal|fileprivate)\(set\)\s+)?(?:weak\s+|unowned\s+|lazy\s+)?(var|let)\s+([a-zA-Z_]\w*)\b(.*)$"#

    static func scan(files: [String]) throws -> [String: SwiftTypeMetrics] {
        let declRegex = try NSRegularExpression(pattern: declPattern)
        let propRegex = try NSRegularExpression(pattern: propPattern)
        let staticRegex = try NSRegularExpression(pattern: #"\b(?:static|class)\s+(?:var|let)\b"#)
        let observerRegex = try NSRegularExpression(pattern: #"\b(?:didSet|willSet)\b"#)
        var table: [String: SwiftTypeMetrics] = [:]
        for file in files {
            let clean = try stripCommentsAndStrings(RepoFiles.read(file))
            scanFile(
                file: file,
                lines: clean.split(separator: "\n", omittingEmptySubsequences: false).map(String.init),
                declRegex: declRegex,
                propRegex: propRegex,
                staticRegex: staticRegex,
                observerRegex: observerRegex,
                into: &table
            )
        }
        return table
    }

    private static func scanFile(
        file: String,
        lines: [String],
        declRegex: NSRegularExpression,
        propRegex: NSRegularExpression,
        staticRegex: NSRegularExpression,
        observerRegex: NSRegularExpression,
        into table: inout [String: SwiftTypeMetrics]
    ) {
        var depth = 0
        var index = 0
        while index < lines.count {
            let line = lines[index]
            if depth == 0, let (kind, name) = matchDecl(line, regex: declRegex) {
                let end = closingBraceLine(lines: lines, from: index)
                var stat = table[name] ?? SwiftTypeMetrics()
                if kind != "extension", stat.kind == nil {
                    stat.kind = kind
                }
                stat.files.insert(file)
                stat.totalLoc += end - index + 1
                tallyProps(
                    lines: lines,
                    range: index ... end,
                    propRegex: propRegex,
                    staticRegex: staticRegex,
                    observerRegex: observerRegex,
                    into: &stat
                )
                table[name] = stat
                index = end + 1
                continue
            }
            depth += braceDelta(line)
            index += 1
        }
    }

    private static func tallyProps(
        lines: [String],
        range: ClosedRange<Int>,
        propRegex: NSRegularExpression,
        staticRegex: NSRegularExpression,
        observerRegex: NSRegularExpression,
        into stat: inout SwiftTypeMetrics
    ) {
        var relDepth = 0
        for lineIdx in range {
            let line = lines[lineIdx]
            if relDepth == 1 {
                inspectMember(
                    line.trimmingCharacters(in: .whitespaces),
                    propRegex: propRegex,
                    staticRegex: staticRegex,
                    observerRegex: observerRegex,
                    into: &stat
                )
            }
            relDepth += braceDelta(line)
        }
    }

    private static func inspectMember(
        _ trimmed: String,
        propRegex: NSRegularExpression,
        staticRegex: NSRegularExpression,
        observerRegex: NSRegularExpression,
        into stat: inout SwiftTypeMetrics
    ) {
        let range = NSRange(trimmed.startIndex..., in: trimmed)
        guard let match = propRegex.firstMatch(in: trimmed, range: range),
              staticRegex.firstMatch(in: trimmed, range: range) == nil,
              let kwRange = Range(match.range(at: 2), in: trimmed),
              let restRange = Range(match.range(at: 4), in: trimmed) else
        {
            return
        }
        let access = Range(match.range(at: 1), in: trimmed).map { String(trimmed[$0]) } ?? "internal"
        let keyword = String(trimmed[kwRange])
        let rest = String(trimmed[restRange])
        if let braceIdx = rest.firstIndex(of: "{") {
            let before = rest[..<braceIdx]
            let after = String(rest[rest.index(after: braceIdx)...])
            let hasObserver = observerRegex.firstMatch(in: after, range: NSRange(after.startIndex..., in: after)) != nil
            if !before.contains("="), !hasObserver {
                return
            }
        }
        stat.storedProps += 1
        if keyword == "var", access != "private", access != "fileprivate", !trimmed.contains("(set)") {
            stat.nonPrivateMutableVars += 1
        }
    }

    private static func matchDecl(_ line: String, regex: NSRegularExpression) -> (String, String)? {
        guard let match = regex.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)),
              let kindRange = Range(match.range(at: 1), in: line),
              let nameRange = Range(match.range(at: 2), in: line) else
        {
            return nil
        }
        return (String(line[kindRange]), String(line[nameRange]))
    }

    private static func closingBraceLine(lines: [String], from start: Int) -> Int {
        var depth = 0
        var opened = false
        var idx = start
        while idx < lines.count {
            for ch in lines[idx] {
                if ch == "{" {
                    depth += 1
                    opened = true
                } else if ch == "}" {
                    depth -= 1
                }
            }
            if opened, depth <= 0 {
                return idx
            }
            idx += 1
        }
        return lines.count - 1
    }

    private static func braceDelta(_ line: String) -> Int {
        var delta = 0
        for ch in line {
            if ch == "{" {
                delta += 1
            } else if ch == "}" {
                delta -= 1
            }
        }
        return delta
    }

    private static func stripCommentsAndStrings(_ source: String) -> String {
        let chars = Array(source)
        var out: [Character] = []
        out.reserveCapacity(chars.count)
        var idx = 0
        while idx < chars.count {
            if chars[idx] == "/", idx + 1 < chars.count, chars[idx + 1] == "/" {
                while idx < chars.count, chars[idx] != "\n" {
                    idx += 1
                }
            } else if chars[idx] == "/", idx + 1 < chars.count, chars[idx + 1] == "*" {
                idx = skipBlockComment(chars, from: idx + 2, out: &out)
            } else if chars[idx] == "\"" {
                idx = skipStringLiteral(chars, from: idx, out: &out)
            } else {
                out.append(chars[idx])
                idx += 1
            }
        }
        return String(out)
    }

    private static func skipBlockComment(_ chars: [Character], from start: Int, out: inout [Character]) -> Int {
        var idx = start
        var depth = 1
        while idx < chars.count, depth > 0 {
            if chars[idx] == "/", idx + 1 < chars.count, chars[idx + 1] == "*" {
                depth += 1
                idx += 2
            } else if chars[idx] == "*", idx + 1 < chars.count, chars[idx + 1] == "/" {
                depth -= 1
                idx += 2
            } else {
                if chars[idx] == "\n" {
                    out.append("\n")
                }
                idx += 1
            }
        }
        return idx
    }

    private static func skipStringLiteral(_ chars: [Character], from start: Int, out: inout [Character]) -> Int {
        let isMultiline = start + 2 < chars.count && chars[start + 1] == "\"" && chars[start + 2] == "\""
        if isMultiline {
            var idx = start + 3
            while idx < chars.count {
                if idx + 2 < chars.count, chars[idx] == "\"", chars[idx + 1] == "\"", chars[idx + 2] == "\"" {
                    return idx + 3
                }
                if chars[idx] == "\\" {
                    idx += 2
                    continue
                }
                if chars[idx] == "\n" {
                    out.append("\n")
                }
                idx += 1
            }
            return idx
        }
        var idx = start + 1
        while idx < chars.count, chars[idx] != "\"" {
            idx += chars[idx] == "\\" ? 2 : 1
        }
        return min(idx + 1, chars.count)
    }
}
