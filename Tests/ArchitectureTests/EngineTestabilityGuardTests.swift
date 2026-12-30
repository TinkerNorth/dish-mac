// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Foundation
import XCTest

/// Mechanical testability & sub-layer guards for `DishEngine` and `DishKernel`:
/// 1. Zero discarded reducer effect outputs (`_ = reduceScreenSession(...)`).
/// 2. Zero uninjected `Date()` calls in coordinators (use `ClockPort` / `now: () -> Date`).
/// 3. Zero static hardware probes in coordinators (use `AudioOutputInfoProviding` / `HardwareCapabilitiesProviding`).
/// 4. Zero real-time waits (`Task.sleep`, `ContinuousClock`, `.sleep(for:`) in control-plane coordinators (use injected `Ticker`).
/// 5. Strict sub-layer import boundaries for `DishEngine/Coordinators/`, `DishEngine/UIState/`, and `DishKernel/`.
final class EngineTestabilityGuardTests: XCTestCase {

    /// Wave-2 locked at zero debt: every Screen/domain coordinator uses `ClockPort`,
    /// `MainActorTicker`, and injected hardware probe protocols.
    private static let allowedLegacyDateFiles: Set<String> = []
    private static let allowedLegacyProbeFiles: Set<String> = []
    private static let allowedLegacySleepFiles: Set<String> = []

    private static let coordinatorAndStoreImports: Set = [
        "Foundation",
        "Observation",
        "DishCore",
        "DishKernel"
    ]

    private var coordinatorFiles: [String] {
        let coordDir = RepoFiles.swiftFiles(under: "Sources/DishEngine/Coordinators")
        let screenCoords = RepoFiles.swiftFiles(under: "Sources/DishEngine/Screen").filter { file in
            let name = URL(fileURLWithPath: file).lastPathComponent
            return name.contains("Coordinator")
                || name.contains("Controller")
                || name.contains("Reconfigurator")
                || name.contains("Host")
                || name.contains("Driver")
                || name.contains("Orchestrator")
                || name.contains("Handler")
                || name.contains("Bridge")
        }
        return (coordDir + screenCoords).sorted()
    }

    func testZeroDiscardedReducerEffectsInSources() throws {
        let regex = try NSRegularExpression(pattern: #"_\s*=\s*(applySessionEvent|reduceScreenSession|reduce\w+Session)\("#)
        var offenders: [String] = []
        for file in RepoFiles.swiftFiles(under: "Sources") {
            let lines = try RepoFiles.offendingLines(in: file) { line in
                let trimmed = line.trimmingCharacters(in: .whitespaces)
                guard !trimmed.hasPrefix("//") else { return false }
                return regex.firstMatch(in: trimmed, range: NSRange(trimmed.startIndex..., in: trimmed)) != nil
            }
            offenders.append(contentsOf: lines)
        }
        XCTAssertEqual(offenders, [], "Every ScreenSessionReducer effect output must be exhaustively interpreted")
    }

    func testCoordinatorsUseInjectedClockInsteadOfRawDate() throws {
        let defaultParam = try NSRegularExpression(pattern: #":\s*Date\s*=\s*Date\(\)|=\s*Date\.init"#)
        var actual: Set<String> = []
        for file in coordinatorFiles {
            let hits = try RepoFiles.offendingLines(in: file) { line in
                let trimmed = line.trimmingCharacters(in: .whitespaces)
                guard !trimmed.hasPrefix("//"), trimmed.contains("Date()") else { return false }
                return defaultParam.firstMatch(in: trimmed, range: NSRange(trimmed.startIndex..., in: trimmed)) == nil
            }
            if !hits.isEmpty {
                actual.insert(file)
            }
        }
        XCTAssertEqual(actual.subtracting(Self.allowedLegacyDateFiles).sorted(), [], "Inject ClockPort instead of Date()")
        XCTAssertEqual(Self.allowedLegacyDateFiles.subtracting(actual).sorted(), [], "Tighten allowedLegacyDateFiles ratchet")
    }

    func testCoordinatorsUseInjectedHardwareProbes() throws {
        let probePattern = #"ScreenAudioOutputUnit\.(currentOutputDeviceInfo|probeMaxOutputChannels)\("#
            + #"|ScreenViewerProbe\.supportsAv1HardwareDecode\(|Host\.current\(\)"#
        let probeRegex = try NSRegularExpression(pattern: probePattern)
        var actual: Set<String> = []
        for file in coordinatorFiles {
            let hits = try RepoFiles.offendingLines(in: file) { line in
                let trimmed = line.trimmingCharacters(in: .whitespaces)
                guard !trimmed.hasPrefix("//") else { return false }
                return probeRegex.firstMatch(in: trimmed, range: NSRange(trimmed.startIndex..., in: trimmed)) != nil
            }
            if !hits.isEmpty {
                actual.insert(file)
            }
        }
        XCTAssertEqual(actual.subtracting(Self.allowedLegacyProbeFiles).sorted(), [], "Inject hardware probe protocols")
        XCTAssertEqual(Self.allowedLegacyProbeFiles.subtracting(actual).sorted(), [], "Tighten allowedLegacyProbeFiles ratchet")
    }

    func testCoordinatorsUseInjectedTickerInsteadOfTaskSleep() throws {
        let wait = try NSRegularExpression(pattern: RepoFiles.realTimeWait)
        var actual: Set<String> = []
        for file in coordinatorFiles {
            let hits = try RepoFiles.offendingLines(in: file) { line in
                let trimmed = line.trimmingCharacters(in: .whitespaces)
                guard !trimmed.hasPrefix("//") else { return false }
                return wait.firstMatch(in: trimmed, range: NSRange(trimmed.startIndex..., in: trimmed)) != nil
            }
            if !hits.isEmpty {
                actual.insert(file)
            }
        }
        XCTAssertEqual(actual.subtracting(Self.allowedLegacySleepFiles).sorted(), [], "Inject Ticker instead of Task.sleep")
        XCTAssertEqual(Self.allowedLegacySleepFiles.subtracting(actual).sorted(), [], "Tighten allowedLegacySleepFiles ratchet")
    }

    func testTheWaitingRuleKnowsEverySpellingAndLeavesTheTickerAlone() throws {
        let wait = try NSRegularExpression(pattern: RepoFiles.realTimeWait)
        let caught = [
            "try? await Task.sleep(nanoseconds: 1)", "let start = ContinuousClock.now", "try await SuspendingClock().sleep(until: end)",
            "try await clock.sleep(for: .seconds(1))", "try await clock.sleep(until: end, tolerance: nil)"
        ]
        for line in caught + ["await ticker.sleep(seconds: 1.0)", "connections.perform(.sleep(detail.id))"] {
            let found = wait.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)) != nil
            XCTAssertEqual(found, caught.contains(line), line)
        }
    }

    func testCoordinatorsAndUiStateImportOnlyPureDataflowAndFoundation() throws {
        let files = RepoFiles.swiftFiles(under: "Sources/DishEngine/Coordinators")
            + RepoFiles.swiftFiles(under: "Sources/DishEngine/UIState")
        for file in files {
            let imports = try RepoFiles.imports(of: RepoFiles.read(file))
            let forbidden = imports.filter { !Self.coordinatorAndStoreImports.contains($0) }
            XCTAssertEqual(
                forbidden,
                [],
                "\(file) imports \(forbidden); Coordinators and UIState allow only \(Self.coordinatorAndStoreImports.sorted())"
            )
        }
    }

    func testDishKernelContainsOnlyDataflowAndTimingPrimitives() {
        let files = RepoFiles.swiftFiles(under: "Sources/DishKernel")
        XCTAssertFalse(files.isEmpty)
        let disallowed = files.filter { $0.contains("/Input/") }
        XCTAssertEqual(disallowed, [], "Sources/DishKernel must hold only dataflow/timing primitives, never Input math")
    }
}
