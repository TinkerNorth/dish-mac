// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Foundation
import XCTest

/// Per-layer architecture enumeration guard walking every production unit
/// across `DishCore`, `DishKernel`, `DishAtomics`, `DishEngine`,
/// `DishCrashUpload`, `Dish/Navigation`, and `Dish/UI/Mappers` against
/// `scripts/test-enumeration.json`.
///
/// Every production unit must have either a mirrored/named test suite, a
/// verified `suite_overrides` entry pointing to existing `.swift` test suites
/// inside `Tests/` with at least one `func test...(` method, or a reasoned
/// entry in the single shrink-only `exemptions` list (`count <= 21`).
final class TestEnumerationTests: XCTestCase {

    /// Pinned shrink-only exemption ceiling enforced in compiled Swift so
    /// raising `max_exemptions` in JSON alone cannot weaken the guard.
    static let maxAllowedExemptions = 21

    /// Exact set of production layers that must remain enumerated.
    static let requiredLayerNames: Set = [
        "DishCore",
        "DishKernel",
        "DishAtomics",
        "DishEngine",
        "DishCrashUpload",
        "Dish/Navigation",
        "Dish/UI/Mappers"
    ]

    struct EnumerationConfig: Decodable {
        struct Layer: Decodable {
            let name: String
            let sourceDir: String
            let extensions: [String]
            let testDir: String
            let tier: String

            enum CodingKeys: String, CodingKey {
                case name
                case sourceDir = "source_dir"
                case extensions
                case testDir = "test_dir"
                case tier
            }
        }

        let schemaVersion: Int
        let maxExemptions: Int
        let layers: [Layer]
        let suiteOverrides: [String: [String]]
        let exemptions: [String: String]

        enum CodingKeys: String, CodingKey {
            case schemaVersion = "schema_version"
            case maxExemptions = "max_exemptions"
            case layers
            case suiteOverrides = "suite_overrides"
            case exemptions
        }
    }

    func testEveryEnumeratedProductionUnitHasASuiteOrShrinkOnlyExemption() throws {
        let root = RepoFiles.root
        let configURL = root.appendingPathComponent("scripts/test-enumeration.json")
        let config = try JSONDecoder().decode(EnumerationConfig.self, from: Data(contentsOf: configURL))
        let errors = Self.validate(
            config: config,
            repoRoot: root,
            pinnedMaxExemptions: Self.maxAllowedExemptions,
            requiredLayerNames: Self.requiredLayerNames
        )
        XCTAssertEqual(errors, [], "Test enumeration violations:\n" + errors.joined(separator: "\n"))
    }

    func testValidatorFailsOnUnmappedUnitBlankReasonExemptionGrowthStaleEntryAndMissingSuite() {
        XCTAssertTrue(
            Self.miniErrors(maxExemptions: 1, overrides: [:], exemptions: [:])
                .contains { $0.contains("Unmapped production unit: Sources/Mini/Beta.swift") }
        )
        XCTAssertTrue(
            Self.miniErrors(maxExemptions: 1, overrides: [:], exemptions: ["Sources/Mini/Beta.swift": "   "])
                .contains { $0.contains("Blank exemption reason") }
        )
        XCTAssertTrue(
            Self.miniErrors(maxExemptions: 0, overrides: [:], exemptions: ["Sources/Mini/Beta.swift": "Hardware edge."])
                .contains { $0.contains("exceeds shrink-only ceiling") }
        )
        XCTAssertTrue(
            Self.miniErrors(
                maxExemptions: 2,
                overrides: ["Sources/Mini/Beta.swift": ["Tests/MiniTests/CompositeTests.swift"]],
                exemptions: ["Sources/Mini/Deleted.swift": "No longer exists."]
            ).contains { $0.contains("Stale exemption entry") }
        )
        XCTAssertTrue(
            Self.miniErrors(
                maxExemptions: 0,
                overrides: ["Sources/Mini/Beta.swift": ["Tests/MiniTests/MissingTests.swift"]],
                exemptions: [:]
            ).contains { $0.contains("missing test file") }
        )
    }

    func testValidatorFailsOnWeakenedPinsEmptyLayerAndInvalidSuiteOverrides() {
        XCTAssertTrue(
            Self.miniErrors(
                maxExemptions: 22,
                overrides: ["Sources/Mini/Beta.swift": ["Tests/MiniTests/CompositeTests.swift"]],
                exemptions: [:],
                pinnedMaxExemptions: Self.maxAllowedExemptions
            ).contains { $0.contains("exceeds pinned ceiling") }
        )
        XCTAssertTrue(
            Self.miniErrors(
                maxExemptions: 0,
                overrides: ["Sources/Mini/Beta.swift": ["Tests/MiniTests/CompositeTests.swift"]],
                exemptions: [:],
                requiredLayerNames: ["Mini", "DishAtomics"]
            ).contains { $0.contains("Layer set mismatch") }
        )
        XCTAssertTrue(
            Self.miniErrors(
                maxExemptions: 0,
                overrides: [:],
                exemptions: [:],
                units: []
            ).contains { $0.contains("discovered 0 production units") }
        )
        for badSuite in ["README.md", "Sources/Mini/Alpha.swift", "Tests/../README.md"] {
            XCTAssertTrue(
                Self.miniErrors(
                    maxExemptions: 0,
                    overrides: ["Sources/Mini/Beta.swift": [badSuite]],
                    exemptions: [:]
                ).contains { $0.contains("must point to a .swift file inside Tests/") },
                badSuite
            )
        }
        XCTAssertTrue(
            Self.miniErrors(
                maxExemptions: 0,
                overrides: ["Sources/Mini/Beta.swift": ["Tests/MiniTests/Helper.swift"]],
                exemptions: [:]
            ).contains { $0.contains("0 test methods") }
        )
    }
}

private extension TestEnumerationTests {

    static let testMethodPattern = #"\bfunc\s+test[A-Za-z0-9_]*\s*\("#

    static func miniErrors(
        maxExemptions: Int,
        overrides: [String: [String]],
        exemptions: [String: String],
        pinnedMaxExemptions: Int? = nil,
        requiredLayerNames: Set<String>? = nil,
        units: [String] = ["Sources/Mini/Alpha.swift", "Sources/Mini/Beta.swift"]
    ) -> [String] {
        let layer = EnumerationConfig.Layer(
            name: "Mini",
            sourceDir: "Sources/Mini",
            extensions: [".swift"],
            testDir: "Tests/MiniTests",
            tier: "tier0_pure_core"
        )
        let config = EnumerationConfig(
            schemaVersion: 1,
            maxExemptions: maxExemptions,
            layers: [layer],
            suiteOverrides: overrides,
            exemptions: exemptions
        )
        return validateInventory(
            config: config,
            unitsByLayer: ["Mini": units],
            testsByLayer: ["Mini": ["Tests/MiniTests/AlphaTests.swift"]],
            suiteTestCounts: [
                "Tests/MiniTests/AlphaTests.swift": 2,
                "Tests/MiniTests/CompositeTests.swift": 1,
                "Tests/MiniTests/Helper.swift": 0
            ],
            pinnedMaxExemptions: pinnedMaxExemptions,
            requiredLayerNames: requiredLayerNames
        )
    }

    static func validate(
        config: EnumerationConfig,
        repoRoot: URL,
        pinnedMaxExemptions: Int? = nil,
        requiredLayerNames: Set<String>? = nil
    ) -> [String] {
        var unitsByLayer: [String: [String]] = [:]
        var testsByLayer: [String: [String]] = [:]

        for layer in config.layers {
            let exts = Set(layer.extensions)
            unitsByLayer[layer.name] = walkFiles(under: layer.sourceDir, repoRoot: repoRoot) { url in
                let stem = url.deletingPathExtension().lastPathComponent
                let ext = "." + url.pathExtension
                return exts.contains(ext) && !stem.contains("+")
            }
            testsByLayer[layer.name] = walkFiles(under: layer.testDir, repoRoot: repoRoot) { $0.pathExtension == "swift" }
        }
        let (suiteTestCounts, pathErrors) = resolveOverrideTestCounts(config: config, repoRoot: repoRoot)
        return pathErrors + validateInventory(
            config: config,
            unitsByLayer: unitsByLayer,
            testsByLayer: testsByLayer,
            suiteTestCounts: suiteTestCounts,
            pinnedMaxExemptions: pinnedMaxExemptions,
            requiredLayerNames: requiredLayerNames
        )
    }

    static func resolveOverrideTestCounts(config: EnumerationConfig, repoRoot: URL) -> ([String: Int], [String]) {
        let testsRoot = normalizedDirectoryPath(repoRoot.appendingPathComponent("Tests").standardizedFileURL.resolvingSymlinksInPath())
        var counts: [String: Int] = [:]
        var errors: [String] = []
        for suites in config.suiteOverrides.values {
            for suite in suites where counts[suite] == nil && isCanonicalTestSwiftPath(suite) {
                let candidate = repoRoot.appendingPathComponent(suite)
                guard FileManager.default.fileExists(atPath: candidate.path) else { continue }
                let resolved = candidate.standardizedFileURL.resolvingSymlinksInPath()
                let resolvedPath = resolved.path.replacingOccurrences(of: "\\", with: "/")
                guard resolvedPath.hasPrefix(testsRoot) else {
                    errors.append("suite_overrides escapes Tests/: \(suite)")
                    continue
                }
                let isFile = (try? resolved.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) ?? false
                guard isFile, let source = try? String(contentsOf: resolved, encoding: .utf8) else { continue }
                counts[suite] = countTestMethods(in: source)
            }
        }
        return (counts, errors)
    }

    static func validateInventory(
        config: EnumerationConfig,
        unitsByLayer: [String: [String]],
        testsByLayer: [String: [String]],
        suiteTestCounts: [String: Int],
        pinnedMaxExemptions: Int? = nil,
        requiredLayerNames: Set<String>? = nil
    ) -> [String] {
        var errors = validateConfigPins(
            config: config,
            pinnedMaxExemptions: pinnedMaxExemptions,
            requiredLayerNames: requiredLayerNames
        )
        var allUnits: Set<String> = []
        for layer in config.layers {
            let units = unitsByLayer[layer.name] ?? []
            if units.isEmpty {
                errors.append("Layer '\(layer.name)' discovered 0 production units")
            }
            allUnits.formUnion(units)
            let tests = testsByLayer[layer.name] ?? []
            for unit in units {
                errors.append(contentsOf: validateUnit(unit, tests: tests, config: config, suiteTestCounts: suiteTestCounts))
            }
        }
        for key in config.suiteOverrides.keys.sorted() where !allUnits.contains(key) {
            errors.append("Stale suite_overrides entry: \(key)")
        }
        for key in config.exemptions.keys.sorted() where !allUnits.contains(key) {
            errors.append("Stale exemption entry: \(key)")
        }
        return errors
    }

    static func validateConfigPins(
        config: EnumerationConfig,
        pinnedMaxExemptions: Int?,
        requiredLayerNames: Set<String>?
    ) -> [String] {
        var errors: [String] = []
        if let cap = pinnedMaxExemptions, config.maxExemptions > cap {
            errors.append("Config max_exemptions \(config.maxExemptions) exceeds pinned ceiling \(cap)")
        }
        if let required = requiredLayerNames {
            let actual = Set(config.layers.map(\.name))
            if actual != required {
                let missing = required.subtracting(actual).sorted()
                let extra = actual.subtracting(required).sorted()
                errors.append("Layer set mismatch: missing=\(missing), unexpected=\(extra)")
            }
        }
        if config.exemptions.count > config.maxExemptions {
            errors.append("Exemption count \(config.exemptions.count) exceeds shrink-only ceiling \(config.maxExemptions)")
        }
        return errors
    }

    static func validateUnit(
        _ unit: String,
        tests: [String],
        config: EnumerationConfig,
        suiteTestCounts: [String: Int]
    ) -> [String] {
        var errors: [String] = []
        let stem = URL(fileURLWithPath: unit).deletingPathExtension().lastPathComponent
        let expected: Set = ["\(stem)Tests", "\(stem)PropertyTests", "\(stem)UnitTests"]
        let auto = tests.filter { expected.contains(URL(fileURLWithPath: $0).deletingPathExtension().lastPathComponent) }
        let explicit = config.suiteOverrides[unit] ?? []
        errors.append(contentsOf: validateOverrideSuites(explicit, for: unit, suiteTestCounts: suiteTestCounts))
        let hasSuites = !auto.isEmpty || !explicit.isEmpty
        let rawReason = config.exemptions[unit]
        let reason = rawReason?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if rawReason != nil, reason.isEmpty {
            errors.append("Blank exemption reason for \(unit)")
        }
        if hasSuites, rawReason != nil {
            errors.append("Unit \(unit) has both mapped suites and an exemption")
        }
        if !hasSuites, reason.isEmpty {
            errors.append("Unmapped production unit: \(unit)")
        }
        return errors
    }

    static func validateOverrideSuites(_ suites: [String], for unit: String, suiteTestCounts: [String: Int]) -> [String] {
        var errors: [String] = []
        for suite in suites {
            if !isCanonicalTestSwiftPath(suite) {
                errors.append("suite_overrides for \(unit) must point to a .swift file inside Tests/: \(suite)")
            } else if let count = suiteTestCounts[suite] {
                if count < 1 {
                    errors.append("suite_overrides for \(unit) references file with 0 test methods: \(suite)")
                }
            } else {
                errors.append("suite_overrides for \(unit) references missing test file: \(suite)")
            }
        }
        return errors
    }

    static func isCanonicalTestSwiftPath(_ suite: String) -> Bool {
        let normalized = suite.replacingOccurrences(of: "\\", with: "/")
        return normalized.hasPrefix("Tests/")
            && normalized.hasSuffix(".swift")
            && !normalized.split(separator: "/").contains("..")
    }

    static func countTestMethods(in source: String) -> Int {
        guard let regex = try? NSRegularExpression(pattern: testMethodPattern) else { return 0 }
        return regex.numberOfMatches(in: source, range: NSRange(source.startIndex..., in: source))
    }

    static func normalizedDirectoryPath(_ url: URL) -> String {
        let norm = url.path.replacingOccurrences(of: "\\", with: "/")
        return norm.hasSuffix("/") ? norm : norm + "/"
    }

    static func walkFiles(under relativeDir: String, repoRoot: URL, include: (URL) -> Bool) -> [String] {
        let dir = repoRoot.appendingPathComponent(relativeDir)
        let rootPath = normalizedDirectoryPath(repoRoot)
        guard let enumerator = FileManager.default.enumerator(
            at: dir,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) else { return [] }
        var out: [String] = []
        for case let url as URL in enumerator {
            let isFile = (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) ?? false
            guard isFile, include(url) else { continue }
            let norm = url.path.replacingOccurrences(of: "\\", with: "/")
            if norm.hasPrefix(rootPath) {
                out.append(String(norm.dropFirst(rootPath.count)))
            }
        }
        return out.sorted()
    }
}
