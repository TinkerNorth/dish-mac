// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Foundation
import XCTest

/// Every design value is a token (CONTRIBUTING, "Touching the UI"): a view
/// outside `Theme.swift` writes no raw colour, derives no colour from a
/// token, and sets no raw font size; DESIGN.md lists every token.
final class ThemeTokenTests: XCTestCase {

    private static let theme = "Sources/Dish/UI/Theme.swift"
    private static let rawColours = [
        "Color(hex:", "Color(red:", "Color(white:", "Color(.sRGB", "Color(.displayP3", "Color(nsColor:",
        "Color.white", "Color.black", "Color.gray", ".white.opacity(", ".black.opacity("
    ]
    private static let rawFonts = [".system(size:", "Font.system(", "Font.custom("]
    /// The cross-repo palette stays whole even where this client has no use
    /// for a name yet.
    private static let sharedPalette: Set = [
        "background", "surface", "surfaceDim", "pictureGround", "primary", "primaryDark", "onPrimary", "onSurface", "muted",
        "outline", "success", "error", "warning", "cardStroke"
    ]

    private struct Token {
        let namespace: String
        let name: String

        var reference: String {
            "\(namespace).\(name)"
        }
    }

    private var viewFiles: [String] {
        RepoFiles.swiftFiles(under: "Sources/Dish").filter { $0 != Self.theme }
    }

    /// Every `static let` declared inside an `enum` of `Theme.swift`.
    private static func tokens() throws -> [Token] {
        var namespace = ""
        var tokens: [Token] = []
        for rawLine in try RepoFiles.read(theme).split(separator: "\n") {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("enum ") {
                namespace = String(line.dropFirst("enum ".count).prefix { $0 != " " })
            } else if rawLine.hasPrefix("}") {
                namespace = ""
            }
            guard !namespace.isEmpty, line.hasPrefix("static let ") else { continue }
            tokens.append(Token(namespace: namespace, name: String(line.dropFirst("static let ".count).prefix { $0 != " " && $0 != ":" })))
        }
        return tokens
    }

    private func assertNoLine(matching needles: [String], message: String) throws {
        for file in viewFiles {
            let offenders = try RepoFiles.offendingLines(in: file) { line in needles.contains { line.contains($0) } }
            XCTAssertEqual(offenders, [], message)
        }
    }

    func testAViewWritesNoRawColour() throws {
        try assertNoLine(matching: Self.rawColours, message: "a colour is a DishTheme token")
    }

    func testAViewDerivesNoColourFromAToken() throws {
        let regex = try NSRegularExpression(pattern: #"DishTheme\.\w+\.opacity\("#)
        for file in viewFiles {
            let offenders = try RepoFiles.offendingLines(in: file) { line in
                regex.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)) != nil
            }
            XCTAssertEqual(offenders, [], "an alpha-tinted colour is its own token")
        }
    }

    func testAViewSetsNoRawFontSize() throws {
        try assertNoLine(matching: Self.rawFonts, message: "a font is a DishFont role")
    }

    /// Every view outside `Theme.swift` uses `.dishFont(_:)` so DishTextSize.large scales
    /// all typography consistently (D-25). Zero static `.font(DishFont.*)` or raw `.font(...)` calls.
    func testEveryViewUsesDynamicDishFontScaling() throws {
        for file in viewFiles {
            let offenders = try RepoFiles.offendingLines(in: file) { line in
                let trimmed = line.trimmingCharacters(in: .whitespaces)
                guard !trimmed.hasPrefix("//") else { return false }
                return trimmed.contains(".font(")
            }
            XCTAssertEqual(offenders, [], "use .dishFont(_:) so Large text scales every role (D-25)")
        }
    }

    /// A kit component draws from the tokens alone (docs/UI_CONTRACT.md, K7):
    /// no raw spacing, padding, corner, frame or glyph size.
    func testAKitComponentSetsNoRawSize() throws {
        let regex =
            try NSRegularExpression(pattern: #"(\b(spacing|cornerRadius|width|height|size|minLength): *|\.padding\((\.\w+, *)?)[1-9]"#)
        for file in RepoFiles.swiftFiles(under: "Sources/Dish/UI/Kit") {
            let offenders = try RepoFiles.offendingLines(in: file) { line in
                regex.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)) != nil
            }
            XCTAssertEqual(offenders, [], "a kit size is a DishSize or DishSpace token")
        }
    }

    func testTheDesignDocumentListsEveryToken() throws {
        let design = try RepoFiles.read("DESIGN.md")
        let tokens = try Self.tokens()
        XCTAssertGreaterThan(tokens.count, 30, "the sweep must see both token sets")
        for token in tokens {
            XCTAssertTrue(design.contains("`\(token.reference)`"), "DESIGN.md lacks \(token.reference)")
        }
    }

    func testEveryTokenOutsideTheSharedPaletteIsDrawn() throws {
        let sources = try RepoFiles.swiftFiles(under: "Sources/Dish").map(RepoFiles.read).joined(separator: "\n")
        for token in try Self.tokens() where !(token.namespace == "DishTheme" && Self.sharedPalette.contains(token.name)) {
            let pattern = NSRegularExpression.escapedPattern(for: token.reference) + "\\b"
            XCTAssertNotNil(sources.range(of: pattern, options: .regularExpression), "\(token.reference) is declared but never drawn")
        }
    }

    /// Exact-value parity against Dish 1.0 tokens (`DishTokens.swift` & `DESIGN.md`):
    /// D-2 light accents, dark error `#FF6B5C`, `card = 18`, `tile = 6`,
    /// D-80 layout floors (`windowMinWidth = 640`, `windowMinHeight = 560`,
    /// `windowDefaultWidth = 1040`, `windowDefaultHeight = 660`,
    /// `contentMaxReading = 680`, `contentMaxGrid = 1440`, `sheetMaxWidth = 560`,
    /// `desktopCardWidth = 340`, `setupColumn = 600`), `DishFont.Large` (D-25) + Increase Contrast (D-60).
    func testDishTokensExactValuesMatchSpecAndDesignDoc() throws {
        let tokens = try RepoFiles.read("Sources/DishTokens/DishTokens.swift")
        let design = try RepoFiles.read("DESIGN.md")
        let requiredTokens = [
            "windowDefaultWidth: CGFloat = 1040",
            "windowDefaultHeight: CGFloat = 660",
            "windowMinWidth: CGFloat = 640",
            "windowMinHeight: CGFloat = 560",
            "contentMaxReading: CGFloat = 680",
            "contentMaxGrid: CGFloat = 1440",
            "sheetMaxWidth: CGFloat = 560",
            "setupColumn: CGFloat = 600",
            "desktopCardWidth: CGFloat = 340",
            "card: CGFloat = 18",
            "tile: CGFloat = 6",
            "0x0D748E",
            "0x197B39",
            "0x916019",
            "0xC0392B",
            "0xB83B77",
            "0xFF6B5C",
            "enum Large",
            "enum DishPlayPillColors",
            "qrQuietZone",
            "qrModule",
            "accessibilityHighContrastDarkAqua"
        ]
        for needle in requiredTokens {
            XCTAssertTrue(tokens.contains(needle), "Sources/DishTokens/DishTokens.swift must declare \(needle)")
        }
        let requiredDesignValues = [
            "#0D748E", "#197B39", "#916019", "#C0392B", "#B83B77", "#FF6B5C",
            "`DishTheme.playPillSurface`", "`DishTheme.playPillText`", "`DishTheme.playPillMuted`", "`DishTheme.playPillBorder`",
            "| `DishSize.windowDefaultWidth` | 1040 |",
            "| `DishSize.windowDefaultHeight` | 660 |",
            "| `DishSize.windowMinWidth` | 640 |",
            "| `DishSize.windowMinHeight` | 560 |",
            "| `DishSize.contentMaxReading` | 680 |",
            "| `DishSize.contentMaxGrid` | 1440 |",
            "| `DishSize.sheetMaxWidth` | 560 |",
            "| `DishSize.desktopCardWidth` | 340 |",
            "| `DishSize.cardRadius` | 18 |"
        ]
        for needle in requiredDesignValues {
            XCTAssertTrue(design.contains(needle), "DESIGN.md must document Dish 1.0 value \(needle)")
        }
    }
}
