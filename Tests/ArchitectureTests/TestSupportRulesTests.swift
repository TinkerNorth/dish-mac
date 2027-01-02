// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Foundation
import XCTest

/// What every test needs is written once, in `Tests/Support`, where each test target can reach it.
final class TestSupportRulesTests: XCTestCase {

    private static let sharedWait = "Tests/Support/DishTestSupport/Waiting.swift"

    private static let pause = [
        #"(?:try[?!]?\s+)?(?:await\s+)?"#,
        #"(?:(?:Task|Thread)\.sleep|Task(?:<[^>]+>)?\.yield|\bu?sleep|RunLoop[^\n{}]*\.run|CFRunLoopRunInMode)\([^\n]*\)"#
    ].joined()
    private static let yieldCall = #"\bTask(?:<[^>]+>)?\.yield\(\)"#
    /// A loop that only pauses, and may return/break or bump a counter once it has looked.
    /// One that asks with `await` is not: its question takes a round trip, which `waitUntil` does not make.
    private static let wait = [
        #"(?:\b(?:while|for|repeat)\b[^\n]*|(?m:^)[ \t]*(?:while|for)\b(?:[^{}]|\{[^{}\n]*\}(?![ \t]*\n))*)\{\s*"#,
        #"(?:(?:(?:if|guard)\b(?![^\n]*\bawait\b)[^\n]*\{\s*(?:return|break)[^\n}]*\s*\}|\w+\s*\+=\s*1)\s*)*"#,
        "(?:\(pause)\\s*)+",
        #"(?:(?:(?:if|guard)\b(?![^\n]*\bawait\b)[^\n]*\{\s*(?:return|break)[^\n}]*\s*\}|\w+\s*\+=\s*1)\s*)*\}"#
    ].joined()

    func testATestWaitsWithTheSharedWaitAlone() throws {
        for file in RepoFiles.swiftFiles(under: "Tests") where file != Self.sharedWait && !file.hasPrefix("Tests/ArchitectureTests/") {
            XCTAssertEqual(try Self.waits(in: RepoFiles.read(file)), [], "\(file): await waitUntil { ... } from DishTestSupport")
        }
        XCTAssertEqual(try Self.waits(in: RepoFiles.read(Self.sharedWait)).count, 1, "the shared wait moved")
    }

    /// A yield promises no order: the task that was to take its turn may not have, and then the test fails now and again.
    func testNoTestCountsOnAYield() throws {
        for file in RepoFiles.swiftFiles(under: "Tests") where !file.hasPrefix("Tests/ArchitectureTests/") {
            let yields = try RepoFiles.offendingLines(in: file) { Self.containsYield($0) }
            XCTAssertEqual(yields, [], "wait for what the task does")
        }
        XCTAssertTrue(Self.containsYield("await Task.yield()"))
        XCTAssertTrue(Self.containsYield("await Task<Never, Never>.yield()"))
        XCTAssertFalse(Self.containsYield("// await Task<Never, Never>.yield()"))
    }

    func testTheRuleKnowsAWaitByAnyShape() throws {
        let waits = [
            "while Date() < end {\n if done() {\n return true\n }\n try? await Task.sleep(nanoseconds: 1)\n }",
            "while true {\n guard !done() else { return true }\n usleep(100)\n }",
            "while !boxes.contains { $0.isFull }, Date() < end {\n Thread.sleep(forTimeInterval: 0.05)\n }",
            "for _ in 0 ..< 200 where !done() {\n try await Task.sleep(for: .milliseconds(10))\n await Task.yield()\n }",
            "while !done() {\n RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.01))\n }",
            "repeat {\n CFRunLoopRunInMode(.defaultMode, 0.01, false)\n } while !done()",
            "while decoded < 10\n || !boxes.contains { $0.isFull },\n Date() < end\n {\n usleep(100)\n }",
            "while !done() {\n attempts += 1\n usleep(100)\n }",
            "while !done() {\n // pause briefly\n usleep(100)\n }",
            "while true {\n if done() {\n break\n }\n try? await Task.sleep(for: .milliseconds(5))\n }"
        ]
        let others = [
            "while Date() < end {\n if try await answers() {\n return true\n }\n try? await Task.sleep(nanoseconds: 1)\n }",
            "for tick in 0 ..< 3 {\n send(tick)\n Thread.sleep(forTimeInterval: 0.005)\n }",
            "while !taken {\n Thread.sleep(forTimeInterval: 0.0001)\n taken = ring.push(event)\n }",
            "for pad in pads { pad.start() }\n queue.async {\n Thread.sleep(forTimeInterval: 0.1)\n }"
        ]
        for wait in waits {
            XCTAssertEqual(try Self.waits(in: wait), [1], wait)
        }
        for other in others {
            XCTAssertEqual(try Self.waits(in: other), [], other)
        }
    }

    /// `XCTestCase+Defaults.swift` was there twice, word for word, for want of a target both could reach.
    func testNoTwoTestFilesHaveOneName() {
        let names = RepoFiles.swiftFiles(under: "Tests").map { ($0 as NSString).lastPathComponent }
        let twice = Dictionary(grouping: names) { $0 }.filter { $0.value.count > 1 }.keys.sorted()
        XCTAssertEqual(twice, [], "share it from Tests/Support")
    }

    private static func containsYield(_ line: String) -> Bool {
        !line.trimmingCharacters(in: .whitespaces).hasPrefix("//") && line.range(of: yieldCall, options: .regularExpression) != nil
    }

    /// The lines these loops start on.
    private static func waits(in source: String) throws -> [Int] {
        let code = source.replacingOccurrences(of: #"(?m)^\s*//[^\n]*"#, with: "", options: .regularExpression)
        let regex = try NSRegularExpression(pattern: wait)
        return regex.matches(in: code, range: NSRange(code.startIndex..., in: code)).compactMap { match in
            Range(match.range, in: code).map { code[..<$0.lowerBound].count { $0 == "\n" } + 1 }
        }
    }
}
