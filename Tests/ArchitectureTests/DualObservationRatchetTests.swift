// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Foundation
import XCTest

/// Tracks Combine `CurrentValueSubject` mirror properties inside `@Observable`
/// classes across `Sources/DishEngine/` and `Sources/DishKernel/`.
///
/// The ratchet starts at the Wave-0 baseline (30) and burns strictly down to 0
/// across Waves 1–4 as internal collaborators migrate off Combine mirrors.
final class DualObservationRatchetTests: XCTestCase {

    /// Strict shrinking ceiling: fails if count exceeds ceiling OR if the
    /// ceiling is looser than the actual count after cleanup.
    private static let maxAllowedCurrentValueSubjectsOnObservableClasses = 27

    func testCurrentValueSubjectMirrorsOnObservableClassesStayWithinRatchet() throws {
        let files = RepoFiles.swiftFiles(under: "Sources/DishEngine") + RepoFiles.swiftFiles(under: "Sources/DishKernel")
        let observableClassRegex = try NSRegularExpression(pattern: #"@Observable\b[\s\S]{0,160}?\bclass\s+[A-Z]\w*"#)
        let subjectPattern = #"^\s*(?:@\w+(?:\([^)]*\))?\s+)*(?:(?:public|package|internal|private|fileprivate)\s+)?"#
            + #"(?:let|var)\s+\w+[^/\n]*CurrentValueSubject<"#
        let subjectDeclRegex = try NSRegularExpression(pattern: subjectPattern, options: .anchorsMatchLines)

        var matches: [String] = []
        for file in files {
            let source = try RepoFiles.read(file)
            let range = NSRange(source.startIndex..., in: source)
            guard observableClassRegex.firstMatch(in: source, range: range) != nil else { continue }
            for hit in subjectDeclRegex.matches(in: source, range: range) {
                guard let matchRange = Range(hit.range, in: source) else { continue }
                let prefix = source[..<matchRange.lowerBound]
                let lineNumber = prefix.split(separator: "\n", omittingEmptySubsequences: false).count
                matches.append("\(file):\(lineNumber)")
            }
        }

        let ceiling = Self.maxAllowedCurrentValueSubjectsOnObservableClasses
        XCTAssertLessThanOrEqual(
            matches.count,
            ceiling,
            "Dual-observation Combine mirrors increased above ratchet (\(ceiling)): \(matches)"
        )
        XCTAssertEqual(
            matches.count,
            ceiling,
            "Tighten DualObservationRatchetTests ceiling from \(ceiling) down to \(matches.count)"
        )
    }
}
