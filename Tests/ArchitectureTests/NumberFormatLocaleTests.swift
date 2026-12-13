// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Foundation
import XCTest

/// Every `String(format:` in `Sources/` must pass an explicit `locale:` argument
/// (ported from Android's `NumberFormatLocaleTests`): wire protocol, hex dumps,
/// PINs, USB IDs, and benchmark CSV/Markdown tables must use `en_US_POSIX` so
/// Arabic/Hindi/European system locales never corrupt ASCII digits or decimal
/// separators; localized UI mappers pass an explicit catalog/display locale.
final class NumberFormatLocaleTests: XCTestCase {

    private var sourceFiles: [String] {
        RepoFiles.swiftFiles(under: "Sources")
    }

    func testEveryStringFormatSpecifiesAnExplicitLocale() throws {
        var totalChecked = 0
        for file in sourceFiles {
            let lines = try RepoFiles.read(file).split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
            for (index, raw) in lines.enumerated() {
                let trimmed = raw.trimmingCharacters(in: .whitespaces)
                guard !trimmed.hasPrefix("//"), trimmed.contains("String(format:") else { continue }
                totalChecked += 1
                let window = lines[index ..< min(lines.count, index + 4)].joined(separator: " ")
                XCTAssertTrue(
                    window.contains("locale:"),
                    "\(file):\(index + 1) calls String(format:) without an explicit locale:"
                )
            }
        }
        XCTAssertGreaterThan(totalChecked, 10, "the sweep must inspect all String(format:) calls across Sources/")
    }

    func testNonUiLayersAlwaysUsePosixLocaleForFormatting() throws {
        let nonUiRoots = ["Sources/DishCore", "Sources/DishEngine", "Sources/DishBench", "Sources/DishKernel", "Sources/DishCrashUpload"]
        for root in nonUiRoots {
            for file in RepoFiles.swiftFiles(under: root) {
                let source = try RepoFiles.read(file)
                guard source.contains("String(format:") else { continue }
                XCTAssertTrue(
                    source.contains(#"Locale(identifier: "en_US_POSIX")"#),
                    "\(file) formats wire/technical text and must use Locale(identifier: \"en_US_POSIX\")"
                )
            }
        }
    }
}
