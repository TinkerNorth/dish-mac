// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Foundation
import XCTest

/// Static code-shape guardrails (converged across Apple & Android fleets):
/// zero `try!`, zero `as!`, zero `fatalError`, zero `.sheet(`, bounded inline
/// View action closures (`<= 4` statements), zero overlay pops inside
/// `Binding(get:set:)` setters, and zero unstructured `Task {` inside pure Kit.
final class CodeShapeRulesTests: XCTestCase {

    private static let uiClosureRoots = [
        "Sources/Dish/UI/Pages",
        "Sources/Dish/UI/Play"
    ]
    private static let maxInlineActionStatements = 4
    private static let actionTriggers = ["Button {", "RowButton {", ".onAppear {", ".onDisappear {", ".onChange("]
    private static let compositionRoot = [
        "Sources/DishEngine/AppContainer.swift",
        "Sources/DishEngine/Adapters/AppContainerAdapters.swift"
    ]
    private static let pictureHost = "Sources/Dish/Services/PictureMetalHostView.swift"
    private static let delayedBlock = #"DispatchQueue\.main\.asyncAfter"#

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

    func testNoJsonSerializationInProductionSources() throws {
        for file in productionSwiftFiles {
            let offenders = try RepoFiles.offendingLines(in: file) { line in
                let trimmed = line.trimmingCharacters(in: .whitespaces)
                guard !trimmed.hasPrefix("//") else { return false }
                return trimmed.contains("JSONSerialization")
            }
            XCTAssertEqual(offenders, [], "use typed Codable with JSONDecoder/JSONEncoder instead of JSONSerialization")
        }
    }

    /// One ticker, the composition root's, drives every main-actor timer, so a test can drive them all.
    func testMainActorTimersRunOnTheInjectedTicker() throws {
        for file in productionSwiftFiles {
            let offenders = try codeLines(in: file, matching: Self.ownTimer(in: file))
            XCTAssertEqual(offenders, [], "schedule on the MainActorTicker the composition root hands down")
        }
        let excepted = try codeLines(in: Self.pictureHost, matching: Self.delayedBlock)
        XCTAssertNotEqual(excepted, [], "\(Self.pictureHost) no longer needs its exception: drop it")
    }

    func testTheTimerRuleCatchesADefaultTickerAndADelayedBlock() {
        let defaultTicker = "        ticker: any MainActorTicker = TimerTicker()"
        let delayedBlock = "        DispatchQueue.main.asyncAfter(deadline: .now() + 1, execute: item)"
        let hub = "Sources/DishEngine/Network/ConnectionHub.swift"
        let root = Self.compositionRoot
        let caught = [(defaultTicker, hub), (defaultTicker, Self.pictureHost), (delayedBlock, hub), (delayedBlock, root[0])]
        let allowed = [(defaultTicker, root[0]), (defaultTicker, root[1]), (delayedBlock, Self.pictureHost)]
        for (line, file) in caught {
            XCTAssertNotNil(line.range(of: Self.ownTimer(in: file), options: .regularExpression), "\(file): \(line)")
        }
        for (line, file) in allowed {
            XCTAssertNil(line.range(of: Self.ownTimer(in: file), options: .regularExpression), "\(file): \(line)")
        }
    }

    func testTheControllerDatabaseCacheHoldsNoLockAcrossItsDiskWork() throws {
        let locks = #"\b(?:LockedBox|TrackedLock|OSAllocatedUnfairLock|NSLock)\b"#
        let offenders = try codeLines(in: "Sources/DishEngine/ControllerDb/ControllerDbCache.swift", matching: locks)
        XCTAssertEqual(offenders, [], "the cache's own serial queue orders its files")
    }

    /// The lock-statistics build counts a `TrackedLock` and no other.
    func testEveryLockInTheEngineIsATrackedLock() throws {
        let rawLock = #"\bNS(?:Recursive)?Lock\(|OSAllocatedUnfairLock|os_unfair_lock|pthread_mutex"#
        let owners = #"/Util/(?:TrackedLock|LockStats)\.swift$|/Measurement/"#
        let files = RepoFiles.swiftFiles(under: "Sources/DishEngine")
        for file in files where file.range(of: owners, options: .regularExpression) == nil {
            let offenders = try codeLines(in: file, matching: rawLock)
            XCTAssertEqual(offenders, [], "CONTRIBUTING.md: a new lock is a TrackedLock with an area.thing name")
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

    func testNoSprawlingInlineActionClosuresInViews() throws {
        var offenders: [String] = []
        for root in Self.uiClosureRoots {
            for file in RepoFiles.swiftFiles(under: root) {
                let lines = try RepoFiles.read(file).split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
                for index in lines.indices {
                    let trimmed = lines[index].trimmingCharacters(in: .whitespaces)
                    guard !trimmed.hasPrefix("//"), Self.actionTriggers.contains(where: { trimmed.contains($0) }) else { continue }
                    let bodyLines = Self.closureStatementLines(lines: lines, startIndex: index)
                    if bodyLines > Self.maxInlineActionStatements {
                        offenders.append("\(file):\(index + 1): \(bodyLines) statements inline; extract a named method")
                    }
                }
            }
        }
        XCTAssertEqual(offenders, [], "extract multi-statement inline closures into named helper methods")
    }

    func testNoOverlayPopInsideBindingSetter() throws {
        let bannedCalls = ["popTopOverlayLayer", "handlePlayOverlayBack"]
        var offenders: [String] = []
        for file in RepoFiles.swiftFiles(under: "Sources/Dish") {
            let source = try RepoFiles.read(file)
            for block in Self.bindingSetterBlocks(in: source) where bannedCalls.contains(where: { block.contains($0) }) {
                offenders.append(file)
            }
        }
        XCTAssertEqual(offenders, [], "Binding(get:set:) setters must call idempotent dismiss helpers, never popTopOverlayLayer")
    }

    func testNoUnstructuredTaskInKitViews() throws {
        let taskRegex = try NSRegularExpression(pattern: #"\bTask\s*\{"#)
        var offenders: [String] = []
        for file in RepoFiles.swiftFiles(under: "Sources/Dish/UI/Kit") {
            let lines = try RepoFiles.offendingLines(in: file) { line in
                let trimmed = line.trimmingCharacters(in: .whitespaces)
                guard !trimmed.hasPrefix("//") else { return false }
                return taskRegex.firstMatch(in: trimmed, range: NSRange(trimmed.startIndex..., in: trimmed)) != nil
            }
            offenders.append(contentsOf: lines)
        }
        XCTAssertEqual(offenders, [], "Sources/Dish/UI/Kit must use structured .task(id:) or caller actions, never raw Task {")
    }

    /// D-117 / MAC-27: display sleep never enters the sleep/zero-inputs path; only `decideHostPowerTransition`
    /// inside `applyPowerFact` may trigger `zeroAndSendAll()` or sleep session teardown.
    func testDisplaySleepNeverZerosInputsOrEndsSessions() throws {
        let source = try RepoFiles.read("Sources/DishEngine/Coordinators/AppLifecycleCoordinator.swift")
        XCTAssertTrue(source.contains("decideHostPowerTransition("), "power facts must route through the pure decision")
        let displaySleepBlock = try XCTUnwrap(
            source.firstMatch(of: #/func handleDisplaysDidSleep\(\) \{([\s\S]*?)\n    \}/#)?.1,
            "handleDisplaysDidSleep must exist"
        )
        XCTAssertFalse(displaySleepBlock.contains("zeroAndSendAll"), "display sleep must never release held inputs")
        XCTAssertFalse(displaySleepBlock.contains("closeSessionsForSleep"), "display sleep must never close sessions")
        XCTAssertFalse(displaySleepBlock.contains("stopSessionsForSleep"), "display sleep must never stop sessions")
        XCTAssertTrue(displaySleepBlock.contains("applyPowerFact(.displaysDidSleep)"))
    }

    /// MAC-19: retry backoff and telemetry countdowns must use monotonic uptime (`ClockPort.uptimeSeconds`),
    /// never wall-clock `Date()` / `timeIntervalSince1970` that can step backwards on NTP or timezone/clock edits.
    func testReconnectCountdownNeverUsesWallClockDate() throws {
        let targets = [
            "Sources/DishEngine/Network/SatelliteReconnectScheduler.swift",
            "Sources/DishEngine/Network/HostTelemetryStore.swift"
        ]
        for file in targets {
            let offenders = try codeLines(in: file, matching: #"\bDate\(\)|timeIntervalSince1970"#)
            XCTAssertEqual(offenders, [], "\(file) must use monotonic clock, never wall-clock Date()")
        }
    }

    /// Every spelling of a main-actor timer that `file` may not hold: the ticker is made by the
    /// composition root alone, and only the picture's host may delay a block on the main queue.
    private static func ownTimer(in file: String) -> String {
        guard file != "Sources/DishKernel/ClockPort.swift" else { return "(?!)" }
        var spellings = [#"makeTimerSource\([^)]*\.main\)"#, #"\bTimer(?:\.scheduledTimer|\.publish)?\("#]
        if !compositionRoot.contains(file) {
            spellings.append(#"TimerTicker(?:\.init)?\("#)
        }
        if file != pictureHost {
            spellings.append(delayedBlock)
        }
        return spellings.joined(separator: "|")
    }

    /// The lines of `file`, comments aside, that `pattern` matches.
    private func codeLines(in file: String, matching pattern: String) throws -> [String] {
        try RepoFiles.offendingLines(in: file) { line in
            !line.trimmingCharacters(in: .whitespaces).hasPrefix("//")
                && line.range(of: pattern, options: .regularExpression) != nil
        }
    }

    private static func closureStatementLines(lines: [String], startIndex: Int) -> Int {
        guard let openBrace = lines[startIndex].firstIndex(of: "{") else { return 0 }
        let afterBrace = lines[startIndex][lines[startIndex].index(after: openBrace)...]
        if afterBrace.contains("}") {
            return 1
        }
        var depth = 1
        var statements = 0
        var cursor = startIndex + 1
        while cursor < lines.count, depth > 0 {
            let trimmed = lines[cursor].trimmingCharacters(in: .whitespaces)
            var closedHere = false
            for ch in trimmed {
                if ch == "{" {
                    depth += 1
                } else if ch == "}" {
                    depth -= 1
                    if depth == 0 {
                        closedHere = true
                        break
                    }
                }
            }
            if !closedHere, depth > 0, !trimmed.isEmpty, !trimmed.hasPrefix("//"), !trimmed.hasPrefix("}") {
                statements += 1
            }
            cursor += 1
        }
        return statements
    }

    private static func bindingSetterBlocks(in source: String) -> [String] {
        var blocks: [String] = []
        var searchStart = source.startIndex
        while let bindingRange = source.range(of: "Binding(", range: searchStart ..< source.endIndex) {
            let tail = source[bindingRange.upperBound...]
            if let setRange = tail.range(of: "set:"),
               let openBrace = source[setRange.upperBound...].firstIndex(of: "{")
            {
                var depth = 0
                var idx = openBrace
                while idx < source.endIndex {
                    if source[idx] == "{" {
                        depth += 1
                    } else if source[idx] == "}" {
                        depth -= 1
                        if depth == 0 {
                            blocks.append(String(source[openBrace ... idx]))
                            break
                        }
                    }
                    idx = source.index(after: idx)
                }
            }
            searchStart = bindingRange.upperBound
        }
        return blocks
    }
}
