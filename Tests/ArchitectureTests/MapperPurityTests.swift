// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Foundation
import XCTest

/// Every file under `Sources/Dish/UI/Mappers/` must be a pure value-to-value
/// transformation: zero references to `AppModel`, `AppContainer`, or observable
/// UI stores, zero `async` functions or `Task {` spawns, zero uninjected `Date()`
/// reads, and zero AppKit/Foundation IO singletons.
final class MapperPurityTests: XCTestCase {

    private var mapperFiles: [String] {
        RepoFiles.swiftFiles(under: "Sources/Dish/UI/Mappers")
    }

    func testMappersExist() {
        XCTAssertGreaterThan(mapperFiles.count, 10, "the sweep must cover all UI mappers")
    }

    func testMappersNeverReferenceModelsContainersOrStores() throws {
        let banned = [
            "AppModel",
            "AppContainer",
            "PlaySessionStore",
            "ConnectionsStore",
            "ControllersStore",
            "LibraryStore",
            "SettingsStore",
            "DiagnosticsStore"
        ]
        let regex = try NSRegularExpression(pattern: #"\b("# + banned.joined(separator: "|") + #")\b"#)
        var offenders: [String] = []
        for file in mapperFiles {
            let lines = try RepoFiles.offendingLines(in: file) { line in
                let trimmed = line.trimmingCharacters(in: .whitespaces)
                guard !trimmed.hasPrefix("//") else { return false }
                return regex.firstMatch(in: trimmed, range: NSRange(trimmed.startIndex..., in: trimmed)) != nil
            }
            offenders.append(contentsOf: lines)
        }
        XCTAssertEqual(offenders, [], "UI mappers must accept pure value inputs, never models, containers, or UI stores")
    }

    func testMappersContainNoAsyncFunctionsOrTaskSpawns() throws {
        let regex = try NSRegularExpression(pattern: #"\basync\b|\bTask\s*\{"#)
        var offenders: [String] = []
        for file in mapperFiles {
            let lines = try RepoFiles.offendingLines(in: file) { line in
                let trimmed = line.trimmingCharacters(in: .whitespaces)
                guard !trimmed.hasPrefix("//") else { return false }
                return regex.firstMatch(in: trimmed, range: NSRange(trimmed.startIndex..., in: trimmed)) != nil
            }
            offenders.append(contentsOf: lines)
        }
        XCTAssertEqual(offenders, [], "UI mappers must be synchronous pure functions; move async actions into Pages/")
    }

    /// `eventTimeText` makes a `DateFormatter` for its one time; a list of lines makes one for them all.
    func testNoListOfLinesFormatsItsTimesOneByOne() throws {
        let callers = try mapperFiles.filter { file in
            try !RepoFiles.offendingLines(in: file) { $0.contains("eventTimeText(") && !$0.contains("func ") }.isEmpty
        }
        XCTAssertEqual(callers, ["Sources/Dish/UI/Mappers/ControllerDbMappers.swift"], "share an eventTimeFormatter")
    }

    func testMappersContainNoUninjectedClockOrSystemIO() throws {
        let ioRegex = try NSRegularExpression(pattern: #"\b(NSPasteboard|NSWorkspace|UserDefaults|URLSession)\b"#)
        let dateDefault = try NSRegularExpression(pattern: #":\s*Date\s*=\s*Date\(\)"#)
        var offenders: [String] = []
        for file in mapperFiles {
            let lines = try RepoFiles.offendingLines(in: file) { line in
                let trimmed = line.trimmingCharacters(in: .whitespaces)
                guard !trimmed.hasPrefix("//") else { return false }
                let range = NSRange(trimmed.startIndex..., in: trimmed)
                if ioRegex.firstMatch(in: trimmed, range: range) != nil {
                    return true
                }
                return trimmed.contains("Date()") && dateDefault.firstMatch(in: trimmed, range: range) == nil
            }
            offenders.append(contentsOf: lines)
        }
        XCTAssertEqual(offenders, [], "UI mappers must not touch clocks (except default Date parameters) or system IO")
    }
}
