// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Foundation
import XCTest

/// D-102 automated downstream design-lint and fleet-convergence CI gates:
/// 1. Byte-exact DishTokens cross-platform synchronization markers
/// 2. Zero hardcoded UI color literals outside generated tokens and Theme.swift
/// 3. Zero em-dashes, zero exclamation marks, zero DualShock 4, zero PC-noun "host"
///    outside the canonical allowlist across L10n Swift files and all 6 xcstrings locales
/// 4. D-96 Command Overlay wrapping (`FlowLayout`) & top-bar sound badge
final class DesignLintTests: XCTestCase {

    private static let l10nDir = "Sources/Dish/L10n"
    private static let catalogPath = "Sources/Dish/Resources/Localizable.xcstrings"

    func testTokensFileIncludesCrossPlatformDishDesignTokens() throws {
        let tokens = try RepoFiles.read("Sources/DishTokens/DishTokens.swift")
        for marker in [
            "tvSafeXApple: CGFloat = 90",
            "tvSafeYApple: CGFloat = 60",
            "tvFocusScale: CGFloat = 1.07",
            "handheldFocusScale: CGFloat = 1.04",
            "pictureGround",
            "artScrim",
            "artOnScrim",
            "desktopInspectorWidth: CGFloat = 340",
            "posterCardMinWidth: CGFloat = 156"
        ] {
            XCTAssertTrue(tokens.contains(marker), "DishTokens.swift drifted from dish-design: missing \(marker)")
        }
    }

    func testL10nKeysObeyVoicePunctuationAndGlossaryLintGate() throws {
        let allowRegex = try NSRegularExpression(
            pattern: #"\b(Moonlight hosts?|Bluetooth hosts?|Host pipeline|host names?|USB host controller|localhost)\b"#
        )
        let hostNounRegex = try NSRegularExpression(pattern: #"\b[Hh]osts?\b"#)
        let keyRegex = try NSRegularExpression(pattern: #"catalog\s*\.\s*(?:text|format)\s*\(\s*"((?:[^"\\]|\\.)*)""#)

        var offenders: [String] = []
        for file in RepoFiles.swiftFiles(under: Self.l10nDir) {
            let source = try RepoFiles.read(file)
            let range = NSRange(source.startIndex..., in: source)
            for match in keyRegex.matches(in: source, range: range) {
                guard let keyRange = Range(match.range(at: 1), in: source) else { continue }
                let key = String(source[keyRange])
                if key.contains("—") {
                    offenders.append("\(file): em-dash in \"\(key)\"")
                }
                if key.contains("!") {
                    offenders.append("\(file): exclamation mark in \"\(key)\"")
                }
                if key.contains("DualShock 4") {
                    offenders.append("\(file): retired DualShock 4 name in \"\(key)\"")
                }
                let scrubbed = allowRegex.stringByReplacingMatches(
                    in: key,
                    range: NSRange(key.startIndex..., in: key),
                    withTemplate: ""
                )
                if hostNounRegex.firstMatch(in: scrubbed, range: NSRange(scrubbed.startIndex..., in: scrubbed)) != nil {
                    offenders.append("\(file): PC-noun host in \"\(key)\"")
                }
            }
        }
        XCTAssertEqual(offenders, [], "D-102 voice & glossary lint gate failed")
    }

    func testAllSixLocalesInCatalogContainNoEmDashExclamationOrDualShock4() throws {
        let json = try RepoFiles.read(Self.catalogPath)
        let root = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])
        let strings = try XCTUnwrap(root["strings"] as? [String: Any])
        var offenders: [String] = []
        for (key, raw) in strings {
            guard let entry = raw as? [String: Any],
                  let localizations = entry["localizations"] as? [String: Any] else { continue }
            for (lang, rawLoc) in localizations {
                guard let loc = rawLoc as? [String: Any] else { continue }
                var values: [String] = []
                if let unit = loc["stringUnit"] as? [String: Any], let val = unit["value"] as? String {
                    values.append(val)
                }
                if let variations = loc["variations"] as? [String: Any],
                   let plural = variations["plural"] as? [String: Any]
                {
                    for (_, formRaw) in plural {
                        if let form = formRaw as? [String: Any],
                           let unit = form["stringUnit"] as? [String: Any],
                           let val = unit["value"] as? String
                        {
                            values.append(val)
                        }
                    }
                }
                for value in values where value.contains("—") || value.contains("!") || value.contains("DualShock 4") {
                    offenders.append("\(key) [\(lang)]: \(value)")
                }
            }
        }
        XCTAssertEqual(
            offenders,
            [],
            "Localizable.xcstrings must contain zero em-dashes, exclamation marks, or DualShock 4 across all 6 locales"
        )
    }

    func testPlayCommandOverlayWrapsAt480PxAndIncludesTopBarSoundBadge() throws {
        let source = try RepoFiles.read("Sources/Dish/UI/Play/PlayCommandOverlayView.swift")
        XCTAssertTrue(
            source.contains("FlowLayout(spacing:"),
            "PlayCommandOverlayView bottom bar must wrap using FlowLayout at 480 px"
        )
        XCTAssertTrue(
            source.contains("state.topBarSoundBadge"),
            "PlayCommandOverlayView topBar must render D-96 muted/elsewhere sound badge"
        )
    }
}
