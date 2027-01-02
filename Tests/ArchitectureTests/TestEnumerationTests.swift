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
/// verified `suite_overrides` entry pointing to existing suites, or a reasoned
/// entry in the single shrink-only `exemptions` list (`count <= max_exemptions`).
final class TestEnumerationTests: XCTestCase {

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
        let errors = Self.validate(config: config, repoRoot: root)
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

    private static func miniErrors(
        maxExemptions: Int,
        overrides: [String: [String]],
        exemptions: [String: String]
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
            unitsByLayer: ["Mini": ["Sources/Mini/Alpha.swift", "Sources/Mini/Beta.swift"]],
            testsByLayer: ["Mini": ["Tests/MiniTests/AlphaTests.swift"]],
            existingFiles: Set(["Tests/MiniTests/AlphaTests.swift", "Tests/MiniTests/CompositeTests.swift"])
        )
    }

    static func validate(config: EnumerationConfig, repoRoot: URL) -> [String] {
        var unitsByLayer: [String: [String]] = [:]
        var testsByLayer: [String: [String]] = [:]
        var existingFiles = Set<String>()

        for layer in config.layers {
            let exts = Set(layer.extensions)
            unitsByLayer[layer.name] = walkFiles(under: layer.sourceDir, repoRoot: repoRoot) { url in
                let stem = url.deletingPathExtension().lastPathComponent
                let ext = "." + url.pathExtension
                return exts.contains(ext) && !stem.contains("+")
            }
            let tests = walkFiles(under: layer.testDir, repoRoot: repoRoot) { $0.pathExtension == "swift" }
            testsByLayer[layer.name] = tests
            existingFiles.formUnion(tests)
        }
        for suites in config.suiteOverrides.values {
            for suite in suites where FileManager.default.fileExists(atPath: repoRoot.appendingPathComponent(suite).path) {
                existingFiles.insert(suite)
            }
        }
        return validateInventory(
            config: config, unitsByLayer: unitsByLayer, testsByLayer: testsByLayer, existingFiles: existingFiles
        )
    }

    static func validateInventory(
        config: EnumerationConfig,
        unitsByLayer: [String: [String]],
        testsByLayer: [String: [String]],
        existingFiles: Set<String>
    ) -> [String] {
        var errors: [String] = []
        if config.exemptions.count > config.maxExemptions {
            errors.append("Exemption count \(config.exemptions.count) exceeds shrink-only ceiling \(config.maxExemptions)")
        }
        var allUnits = Set<String>()
        for layer in config.layers {
            let units = unitsByLayer[layer.name] ?? []
            let tests = testsByLayer[layer.name] ?? []
            allUnits.formUnion(units)
            for unit in units {
                let stem = URL(fileURLWithPath: unit).deletingPathExtension().lastPathComponent
                let expected = Set(["\(stem)Tests", "\(stem)PropertyTests", "\(stem)UnitTests"])
                let auto = tests.filter { expected.contains(URL(fileURLWithPath: $0).deletingPathExtension().lastPathComponent) }
                let explicit = config.suiteOverrides[unit] ?? []
                for suite in explicit where !existingFiles.contains(suite) {
                    errors.append("suite_overrides for \(unit) references missing test file: \(suite)")
                }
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

    private static func walkFiles(under relativeDir: String, repoRoot: URL, include: (URL) -> Bool) -> [String] {
        let dir = repoRoot.appendingPathComponent(relativeDir)
        let rootNorm = repoRoot.path.replacingOccurrences(of: "\\", with: "/")
        let rootPath = rootNorm.hasSuffix("/") ? rootNorm : rootNorm + "/"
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
