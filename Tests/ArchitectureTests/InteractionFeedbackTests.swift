// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import XCTest

/// Every clickable control in Dish provides visible hover and press feedback
/// (ported from iOS `InteractionFeedbackTests.swift`, D-21 / D-53):
/// `.buttonStyle(.plain)` and `.buttonStyle(.borderless)` strip interactive
/// feedback and are forbidden everywhere under `Sources/Dish`; raw
/// `NavigationLink` and `Link` bypass `NavigationStore` and workspace seams.
final class InteractionFeedbackTests: XCTestCase {

    private var dishFiles: [String] {
        RepoFiles.swiftFiles(under: "Sources/Dish")
    }

    func testHomeContributesItsPrimaryActionToTheWindowToolbar() throws {
        let home = try RepoFiles.read("Sources/Dish/UI/Pages/HomePage.swift")
        XCTAssertTrue(home.contains("ToolbarItem(placement: .primaryAction)"))
        XCTAssertTrue(home.contains("HomeEmptyBindingCard("), "An empty Home still offers setup in the card")
    }

    func testNoPlainOrBorderlessButtonStyleAnywhere() throws {
        let forbidden = [
            ".buttonStyle(.plain)",
            ".buttonStyle(.borderless)",
            "PlainButtonStyle()",
            "BorderlessButtonStyle()",
            "DishOutlinedButtonStyle"
        ]
        for file in dishFiles {
            let offenders = try RepoFiles.offendingLines(in: file) { line in
                let trimmed = line.trimmingCharacters(in: .whitespaces)
                guard !trimmed.hasPrefix("//") else { return false }
                return forbidden.contains { trimmed.contains($0) }
            }
            XCTAssertEqual(
                offenders,
                [],
                "Use native bordered / borderedProminent, DishWashButtonStyle, or DishCardButtonStyle (D-84)"
            )
        }
    }

    func testNoRawNavigationLinkOrLinkInViews() throws {
        for file in dishFiles {
            let offenders = try RepoFiles.offendingLines(in: file) { line in
                let trimmed = line.trimmingCharacters(in: .whitespaces)
                guard !trimmed.hasPrefix("//") else { return false }
                return trimmed.contains("NavigationLink(") || trimmed.range(of: #"\bLink\("#, options: .regularExpression) != nil
            }
            XCTAssertEqual(offenders, [], "Route navigation through NavigationStore and external URLs through openInWorkspace")
        }
    }

    func testWashAndCardStylesProvideBothHoverAndPressFeedback() throws {
        let theme = try RepoFiles.read("Sources/Dish/UI/Theme.swift")
        XCTAssertTrue(theme.contains("struct DishWashButtonStyle: ButtonStyle"))
        XCTAssertTrue(theme.contains("struct DishCardButtonStyle: ButtonStyle"))
        XCTAssertTrue(theme.contains("DishTheme.hoverWash"))
        XCTAssertTrue(theme.contains("DishTheme.pressedFill"))
        XCTAssertTrue(theme.contains(".onHover"))
    }
}
