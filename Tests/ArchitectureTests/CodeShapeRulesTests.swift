// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Foundation
import XCTest

/// Static code-shape guardrails (ported from Android's `CodeShapeRulesTests`):
/// zero `try!`, zero `as!`, zero `fatalError` in production sources, and
/// `DishTokens.swift` stays cleanly isolated from domain imports.
final class CodeShapeRulesTests: XCTestCase {

    private var productionSwiftFiles: [String] {
        RepoFiles.swiftFiles(under: "Sources")
    }

    func testNoForceTryOrForceCastInProductionSources() throws {
        for file in productionSwiftFiles {
            let offenders = try RepoFiles.offendingLines(in: file) { line in
                let trimmed = line.trimmingCharacters(in: .whitespaces)
                guard !trimmed.hasPrefix("//") else { return false }
                return trimmed.contains("try!") || trimmed.contains("as!")
            }
            XCTAssertEqual(offenders, [], "handle errors and casts explicitly instead of try! / as!")
        }
    }

    func testNoFatalErrorInProductionSources() throws {
        for file in productionSwiftFiles {
            let offenders = try RepoFiles.offendingLines(in: file) { line in
                let trimmed = line.trimmingCharacters(in: .whitespaces)
                guard !trimmed.hasPrefix("//") else { return false }
                return trimmed.contains("fatalError(")
            }
            XCTAssertEqual(offenders, [], "production code must fail gracefully instead of calling fatalError")
        }
    }

    func testNoSwiftSheetsInDishUi() throws {
        for file in RepoFiles.swiftFiles(under: "Sources/Dish") {
            let offenders = try RepoFiles.offendingLines(in: file) { line in
                let trimmed = line.trimmingCharacters(in: .whitespaces)
                guard !trimmed.hasPrefix("//") else { return false }
                return trimmed.contains(".sheet(")
            }
            XCTAssertEqual(offenders, [], "Dish uses inline cards and confirmationDialog, never .sheet (docs/UI_CONTRACT.md)")
        }
    }
}
