// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Foundation
import XCTest

/// A view is layout (docs/UI_CONTRACT.md, "View purity"): every file under
/// `Sources/Dish` that declares a `View` (or extends a known `View`) draws a
/// mapper's state and calls intents. It reads no clock, does no IO, formats
/// no words, subscribes to nothing, observes no engine object and makes no
/// domain decision.
///
/// Rules enforced (V1 to V15):
/// - V1 no clock: `Date()`, `TimelineView`. Every view.
/// - V2 no IO: `NSPasteboard`, `NSWorkspace`, `UserDefaults`, `URLSession`,
///   `ProcessInfo.processInfo`. Every view.
/// - V3 no waiting: `Task.sleep`, `Timer.`, `DispatchQueue.`. Every view.
/// - V4 no subscriptions: `.sink(`. Every view.
/// - V5 no formatting: `String(format:`, `.formatted(`, any `…Formatter`.
/// - V6 approved observable environment types only (never Combine wrappers).
/// - V7 no engine objects (`wifi.`, `moonlight.`, `screen.`, etc.).
/// - V8 observed store surface is facts and intents only.
/// - V9 no decision on store facts.
/// - V10 no token picked in pages.
/// - V11 no boolean rules (`&&`, `||`) in pages.
/// - V12 no fallback words (`??`, `.isEmpty ?`) in pages.
/// - V14 no monolithic `shellFacts` reads in any view.
/// - V15 bounded store member fan-in (`<= 20` distinct members per view).
final class ViewPurityTests: XCTestCase {

    private enum Scope {
        case everyView
        case pages
    }

    private struct Rule {
        let name: String
        let pattern: String
        let scope: Scope
    }

    private static let engineObjects = [
        "wifi", "moonlight", "updates", "crashLog", "diagnostics", "diagnosticsLog", "inspector", "settings", "keepAwake", "theme",
        "background", "updatePreferences", "crashReporting", "input", "hub", "screen"
    ]
    private static let observable: Set = ["AppModel", "NavigationStore", "DishNotificationCenter"]
    private static let lookups = "first|filter|contains|isEmpty|count|map"
    private static let maxStoreMemberFanIn = 20

    /// Wave-0 shrinking fan-in ratchet; burns down to `[:]` in Wave 3 when
    /// views migrate from monolithic `AppModel` to the 6 scoped UI stores.
    private static let fanInRatchet: [String: Int] = [
        "Sources/Dish/UI/Play/PlayWindowView.swift": 51,
        "Sources/Dish/UI/Pages/PcDetailPage.swift": 47,
        "Sources/Dish/UI/Pages/HomePage.swift": 35,
        "Sources/Dish/UI/Shell/ShellView.swift": 27,
        "Sources/Dish/UI/Pages/SettingsSections.swift": 21,
        "Sources/Dish/UI/Pages/EditBindingPage.swift": 21
    ]

    private static let rules = [
        Rule(name: "V1 no clock", pattern: #"Date\(\)|TimelineView"#, scope: .everyView),
        Rule(name: "V2 no IO", pattern: #"NSPasteboard|NSWorkspace|UserDefaults|URLSession|ProcessInfo\.processInfo"#, scope: .everyView),
        Rule(name: "V3 no waiting", pattern: #"Task\.sleep|\bTimer\.|DispatchQueue\."#, scope: .everyView),
        Rule(name: "V4 no subscriptions", pattern: #"\.sink\("#, scope: .everyView),
        Rule(name: "V5 no formatting", pattern: #"String\(format:|\.formatted\(|\b\w*Formatter\b"#, scope: .everyView),
        Rule(name: "V7 no engine objects", pattern: #"(?<![\w.$])("# + engineObjects.joined(separator: "|") + #")\."#, scope: .everyView),
        Rule(
            name: "V9 no decision on the model",
            pattern: #"\b(if|guard|switch)\b.*\bmodel\.\w+\b(?!\()|\bmodel\.[\w.]+\s+\?\s|\bmodel\.\w+(\.\w+)*\.("# + lookups + #")\b"#,
            scope: .everyView
        ),
        Rule(name: "V10 no token picked", pattern: #"\?\s*(DishTheme\.\w+|DishColor\.\w+|DishFont\.\w+|Color\.clear)\s*:"#, scope: .pages),
        Rule(name: "V11 no boolean rules", pattern: #"&&|\|\|"#, scope: .pages),
        Rule(name: "V12 no fallback words", pattern: #"\?\?|\.isEmpty\s*\?"#, scope: .pages)
    ]

    private static let allowed: [String: Set<String>] = [
        "Sources/Dish/UI/DishLoaders.swift": ["V1 no clock"]
    ]

    private static let notViews = [
        "Sources/Dish/DishApp.swift",
        "Sources/Dish/AppKitLifecycle.swift",
        "Sources/Dish/Services",
        "Sources/Dish/UI/Mappers"
    ]

    private static let components = [
        "Sources/Dish/UI/Kit/",
        "Sources/Dish/UI/BrandIcon",
        "Sources/Dish/UI/DishLoaders.swift",
        "Sources/Dish/UI/Theme.swift"
    ]

    private static func declaresAView(_ source: String) -> Bool {
        source.range(of: #"(struct|extension)\s+\w+(<[^>]*>)?\s*:\s*([\w, ]*,\s*)?View\b"#, options: .regularExpression) != nil
    }

    private static func isNotAView(_ file: String) -> Bool {
        notViews.contains { file.hasPrefix($0) }
    }

    /// Sweeps every file declaring `: View` PLUS every `extension <KnownView>`
    /// file (closing the `PlayCommandOverlayButtons.swift` extension blind spot).
    private var viewFiles: [String] {
        get throws {
            let candidates = RepoFiles.swiftFiles(under: "Sources/Dish").filter { !Self.isNotAView($0) }
            let viewDecl = try NSRegularExpression(pattern: #"(?:struct|extension)\s+(\w+)(?:<[^>]*>)?\s*:\s*(?:[\w, ]*,\s*)?View\b"#)
            let extDecl = try NSRegularExpression(
                pattern: #"^\s*(?:(?:public|package|internal|private|fileprivate)\s+)?extension\s+(\w+)\b"#,
                options: .anchorsMatchLines
            )
            var knownViews: Set<String> = []
            var sources: [String: String] = [:]
            for file in candidates {
                let source = try RepoFiles.read(file)
                sources[file] = source
                for match in viewDecl.matches(in: source, range: NSRange(source.startIndex..., in: source)) {
                    if let range = Range(match.range(at: 1), in: source) {
                        knownViews.insert(String(source[range]))
                    }
                }
            }
            return candidates.filter { file in
                guard let source = sources[file] else { return false }
                if Self.declaresAView(source) {
                    return true
                }
                let matches = extDecl.matches(in: source, range: NSRange(source.startIndex..., in: source))
                return matches.contains { match in
                    Range(match.range(at: 1), in: source).map { knownViews.contains(String(source[$0])) } ?? false
                }
            }
        }
    }

    private static func isCode(_ line: String) -> Bool {
        !line.trimmingCharacters(in: .whitespaces).hasPrefix("//")
    }

    private static func matches(_ regex: NSRegularExpression, _ line: String) -> Bool {
        regex.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)) != nil
    }

    private static func applies(_ rule: Rule, to file: String) -> Bool {
        let exempt = allowed[file, default: []].contains(rule.name)
        let isComponent = components.contains { file.hasPrefix($0) }
        switch rule.scope {
        case .everyView: return !exempt
        case .pages: return !exempt && !isComponent
        }
    }

    private func offenders(of rule: Rule, in files: [String]) throws -> [String] {
        let regex = try NSRegularExpression(pattern: rule.pattern)
        return try files.filter { Self.applies(rule, to: $0) }.flatMap { file in
            try RepoFiles.offendingLines(in: file) { Self.isCode($0) && Self.matches(regex, $0) }
        }
    }

    // MARK: - The rules

    func testTheSweepSeesThePagesAndNotTheScene() throws {
        let files = try viewFiles
        XCTAssertGreaterThan(files.count, 40, "the sweep must see every page, the shell, the kit, and view extensions")
        XCTAssertTrue(files.contains("Sources/Dish/UI/Pages/SettingsPage.swift"))
        XCTAssertTrue(files.contains("Sources/Dish/UI/Shell/ShellView.swift"))
        XCTAssertTrue(files.contains("Sources/Dish/UI/Play/PlayCommandOverlayButtons.swift"))
        XCTAssertEqual(files.filter(Self.isNotAView), [], "the scene and its seams declare no view")
    }

    func testAViewBreaksNoPurityRule() throws {
        let files = try viewFiles
        for rule in Self.rules {
            XCTAssertEqual(try offenders(of: rule, in: files), [], "\(rule.name): see docs/UI_CONTRACT.md, View purity")
        }
    }

    func testAViewObservesOnlyTheModelTheStoreAndTheToasts() throws {
        let legacyRegex = try NSRegularExpression(pattern: #"@(EnvironmentObject|ObservedObject|StateObject|Bindable)\b"#)
        let envRegex = try NSRegularExpression(pattern: #"@Environment\(\s*(\w+)\.self\s*\)"#)
        for file in try viewFiles {
            let source = try RepoFiles.read(file)
            let range = NSRange(source.startIndex..., in: source)
            XCTAssertNil(
                legacyRegex.firstMatch(in: source, range: range),
                "V6: \(file) must use @Observable @Environment(Type.self), never legacy Combine wrappers or @Bindable"
            )
            let observed = envRegex.matches(in: source, range: range).compactMap { match in
                Range(match.range(at: 1), in: source).map { String(source[$0]) }
            }
            XCTAssertEqual(observed.filter { !Self.observable.contains($0) }, [], "V6: \(file) observes an engine object")
        }
    }

    func testOnlyDiagnosticsReadsTheWholeFacts() throws {
        let regex = try NSRegularExpression(pattern: #"\bmodel\.shellFacts\b"#)
        for file in try viewFiles {
            let offenders = try RepoFiles.offendingLines(in: file) { Self.isCode($0) && Self.matches(regex, $0) }
            XCTAssertEqual(offenders, [], "V14: \(file) must read a narrow *Facts slice instead of model.shellFacts")
        }
    }

    func testAViewReadsOnlyTheModelsFactsAndIntents() throws {
        let known = try Self.modelFacts().union(Self.modelIntents())
        XCTAssertTrue(known.isSuperset(of: ["slots", "shellFacts", "pageAppeared", "startScan"]), "the sweep must read AppModel")
        let regex = try NSRegularExpression(pattern: #"\bmodel\.(\w+)"#)
        for file in try viewFiles {
            let source = try RepoFiles.read(file).split(separator: "\n").map(String.init).filter(Self.isCode).joined(separator: "\n")
            let reads = regex.matches(in: source, range: NSRange(source.startIndex..., in: source)).compactMap { match in
                Range(match.range(at: 1), in: source).map { String(source[$0]) }
            }
            XCTAssertEqual(Set(reads).subtracting(known).sorted(), [], "V8: \(file) reaches past the model's facts and intents")
        }
    }

    /// V15: caps distinct store/model member accesses per view file at `<= 20`.
    func testViewStoreMemberFanInStaysBounded() throws {
        let regex = try NSRegularExpression(pattern: #"\bmodel\.(\w+)"#)
        var offenders: [String] = []
        var staleRatchet: [String] = []
        for file in try viewFiles {
            let source = try RepoFiles.read(file).split(separator: "\n").map(String.init).filter(Self.isCode).joined(separator: "\n")
            let members = Set(regex.matches(in: source, range: NSRange(source.startIndex..., in: source)).compactMap { match in
                Range(match.range(at: 1), in: source).map { String(source[$0]) }
            })
            let limit = Self.fanInRatchet[file] ?? Self.maxStoreMemberFanIn
            if members.count > limit {
                offenders.append("\(file): \(members.count) distinct members (limit \(limit))")
            } else if let ratcheted = Self.fanInRatchet[file], members.count < ratcheted {
                staleRatchet.append("\(file): \(members.count) < ratcheted \(ratcheted)")
            }
        }
        XCTAssertEqual(offenders, [], "V15: view fan-in exceeds \(Self.maxStoreMemberFanIn) store members")
        XCTAssertEqual(staleRatchet, [], "V15: tighten fanInRatchet after shrinking view fan-in")
    }

    func testEveryAllowanceIsStillNeeded() throws {
        for (file, names) in Self.allowed {
            for rule in Self.rules where names.contains(rule.name) {
                let regex = try NSRegularExpression(pattern: rule.pattern)
                let lines = try RepoFiles.offendingLines(in: file) { Self.isCode($0) && Self.matches(regex, $0) }
                XCTAssertFalse(lines.isEmpty, "\(file) no longer needs \(rule.name); drop the allowance")
            }
        }
    }

    func testTheDocumentsNameTheRangeOfRulesThisTestEnforces() throws {
        let source = try RepoFiles.read("Tests/ArchitectureTests/ViewPurityTests.swift")
        let regex = try NSRegularExpression(pattern: #"name: "V(\d+) |XCTAssertEqual\(offenders, \[\], "V(\d+): "#)
        let numbers = regex.matches(in: source, range: NSRange(source.startIndex..., in: source)).flatMap { match in
            (1 ... 2).compactMap { Range(match.range(at: $0), in: source).flatMap { Int(source[$0]) } }
        }
        let enforced = try XCTUnwrap(numbers.max())
        for file in ["CONTRIBUTING.md", "Tests/PARITY.md", "docs/UI_CONTRACT.md"] {
            let text = try RepoFiles.read(file)
            let range = try NSRegularExpression(pattern: #"V1 (?:to|through|-) ?V(\d+)"#)
            let matches = range.matches(in: text, range: NSRange(text.startIndex..., in: text))
            XCTAssertFalse(matches.isEmpty, "\(file) must cite the enforced V1 to V\(enforced) range")
            for match in matches {
                let digits = try XCTUnwrap(Range(match.range(at: 1), in: text))
                let named = try XCTUnwrap(Int(text[digits]))
                XCTAssertEqual(named, enforced, "\(file) names rules V1 to V\(named); the test enforces V1 to V\(enforced)")
            }
        }
    }

    // MARK: - What the model offers

    private static var modelFiles: [String] {
        RepoFiles.swiftFiles(under: "Sources/DishEngine").filter { $0.hasPrefix("Sources/DishEngine/AppModel") }
    }

    private static func modelFacts() throws -> Set<String> {
        let model = try RepoFiles.read("Sources/DishEngine/AppModel.swift")
        let stored = try names(in: model, pattern: #"^\s*package\s+(?:(?:private|internal)\(set\)\s+)?var\s+(\w+)"#)
        let computed = #"^\s*(package\s+)?var\s+(\w+)\s*:[^=\n]*\{\s*$"#
        let derived = try modelFiles.reduce(into: Set<String>()) { all, file in
            try all.formUnion(names(in: RepoFiles.read(file), pattern: computed, group: 2))
        }
        return stored.union(derived)
    }

    private static func modelIntents() throws -> Set<String> {
        try modelFiles.reduce(into: Set<String>()) { all, file in
            try all.formUnion(names(in: RepoFiles.read(file), pattern: #"^\s*(package\s+)?(@discardableResult\s+)?func\s+(\w+)"#, group: 3))
        }
    }

    private static func names(in source: String, pattern: String, group: Int = 1) throws -> Set<String> {
        let regex = try NSRegularExpression(pattern: pattern, options: .anchorsMatchLines)
        let matches = regex.matches(in: source, range: NSRange(source.startIndex..., in: source))
        return Set(matches.compactMap { match in Range(match.range(at: group), in: source).map { String(source[$0]) } })
    }
}
