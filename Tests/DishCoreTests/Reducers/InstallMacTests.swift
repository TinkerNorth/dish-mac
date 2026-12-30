// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import XCTest

/// Whose identity an install finds: every record it can hold against every answer a Mac can give.
final class InstallMacTests: XCTestCase {

    private static let uuid = "8F9A0C1E-51D2-4B6E-9A57-0D1F2E3A4B5C"

    func testTheVerdictForEveryRecordAndEveryAnswer() {
        let table: [(recorded: String?, here: String?, verdict: InstallVerdict)] = [
            (nil, nil, .keep),
            (nil, "this", .adopt),
            ("this", nil, .keep),
            ("this", "this", .keep),
            ("other", "this", .renew)
        ]
        for row in table {
            XCTAssertEqual(installVerdict(recorded: row.recorded, here: row.here), row.verdict, "\(row)")
        }
    }

    /// A mark that came out differently in the next build would take every install for a copied one.
    func testAMacsMarkNeverChanges() {
        let mark = "adef1a506a67bd19044f9d95ddad4f2514617fcc8717eeb059e290a9361c6623"
        for spelling in [Self.uuid, Self.uuid.lowercased()] {
            XCTAssertEqual(installMacMark(hardwareUUID: spelling), mark, spelling)
        }
        XCTAssertNotEqual(installMacMark(hardwareUUID: "1B2C3D4E-6F70-4812-B3C4-D5E6F7089ABC"), mark)
    }

    func testAMacThatDidNotAnswerHasNoMark() {
        XCTAssertNil(installMacMark(hardwareUUID: nil))
        XCTAssertNil(installMacMark(hardwareUUID: ""))
    }
}
