// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Foundation
import XCTest

/// MAC-30 & MAC-29 architecture guards:
/// 1. Every `UserDefaults` key written or read in `Sources/` MUST be named in
///    `PRIVACY.md` Section 2.1, and every preference key listed in `PRIVACY.md`
///    Section 2.1 MUST exist in `Sources/`, so the policy and code can never drift.
/// 2. Every per-PC preference key in `ConnectionStore+Preferences.swift` MUST be
///    registered in `ConnectionStore.perPcDefaultsKeys` so Forget and ID migration
///    can never leave a per-PC setting orphaned.
final class PrivacyPolicyParityTests: XCTestCase {

    func testEveryStoredUserDefaultsKeyIsDocumentedInPrivacyPolicyAndViceVersa() throws {
        let codeKeys = try extractUserDefaultsKeysFromSources()
        XCTAssertFalse(codeKeys.isEmpty, "extractor must find stored UserDefaults keys in Sources/")

        let privacy = try RepoFiles.read("PRIVACY.md")
        let policyKeys = Self.extractDocumentedPreferenceKeys(from: privacy)
        XCTAssertFalse(policyKeys.isEmpty, "extractor must find documented keys in PRIVACY.md Section 2.1")

        let undocumented = codeKeys.subtracting(policyKeys).sorted()
        XCTAssertEqual(
            undocumented,
            [],
            "UserDefaults keys in Sources/ missing from PRIVACY.md §2.1: \(undocumented.joined(separator: ", "))"
        )

        let stale = policyKeys.subtracting(codeKeys).sorted()
        XCTAssertEqual(
            stale,
            [],
            "UserDefaults keys in PRIVACY.md §2.1 no longer present in Sources/: \(stale.joined(separator: ", "))"
        )
    }

    func testExtractorCatchesUndocumentedKey() {
        let synthetic = """
        final class ExampleStore {
            private let defaults: UserDefaults
            static let secretFlag = "secret_undocumented_flag"
            @AppStorage("appstorage_undocumented_key") var storedFlag = false
            @AppStorage(ExternalKeys.crossFileKey) var crossFileFlag = false
            func save() {
                defaults.set(true, forKey: Self.secretFlag)
                defaults.set("x", forKey: "inline_undocumented_key")
                _ = PersistedJsonStore.loadDefaults(
                    [String].self,
                    from: defaults,
                    key: "persisted_blob_key"
                )
                _ = PersistedJsonStore.loadDefaultsString([String].self, from: defaults, key: ExternalKeys.crossFileBlobKey)
            }
        }
        """
        let external: [String: Set<String>] = [
            "ExternalKeys.crossFileKey": ["cross_file_appstorage_key"],
            "ExternalKeys.crossFileBlobKey": ["cross_file_blob_key"]
        ]
        let extracted = Self.extractUserDefaultsKeys(from: synthetic, externalConstants: external)
        XCTAssertTrue(extracted.contains("secret_undocumented_flag"))
        XCTAssertTrue(extracted.contains("inline_undocumented_key"))
        XCTAssertTrue(extracted.contains("appstorage_undocumented_key"))
        XCTAssertTrue(extracted.contains("cross_file_appstorage_key"))
        XCTAssertTrue(extracted.contains("persisted_blob_key"))
        XCTAssertTrue(extracted.contains("cross_file_blob_key"))
    }

    func testPerPcDefaultsRegistryCoversEveryKeyInConnectionStorePreferences() throws {
        let pcPrefsSource = try RepoFiles.read("Sources/DishEngine/Network/PcPreferencesStore.swift")
        let connPrefsSource = try RepoFiles.read("Sources/DishEngine/Network/ConnectionStore+Preferences.swift")
        let combined = pcPrefsSource + "\n" + connPrefsSource
        let allConstants = Self.extractStaticStringConstants(from: combined)
        let migrationOnly: Set = [
            "dish_pc_quick_settings_v1",
            "dish_pc_stream_overrides_v2_migrated"
        ]
        let expected = Set(allConstants.values.flatMap(\.self)).subtracting(migrationOnly)
        guard let prefsRegistry = pcPrefsSource.firstMatch(of: #/static let defaultsKeys:\s*\[String\]\s*=\s*\[([\s\S]*?)\]/#),
              let connRegistry = connPrefsSource.firstMatch(of: #/static let perPcDefaultsKeys:\s*\[String\]\s*=([\s\S]*?)\]/#) else
        {
            XCTFail("PcPreferencesStore.defaultsKeys and ConnectionStore.perPcDefaultsKeys must exist")
            return
        }
        let body = String(prefsRegistry.1) + "\n" + String(connRegistry.1)
        var registered: Set<String> = []
        for match in body.matches(of: #/(?:DefaultsName\.)?([A-Za-z_][A-Za-z0-9_]*)/#) {
            let name = String(match.1)
            if let values = allConstants[name] {
                registered.formUnion(values)
            }
        }
        let missing = expected.subtracting(registered).sorted()
        XCTAssertEqual(
            missing,
            [],
            "Per-PC preference keys missing from per-PC defaults registry: \(missing.joined(separator: ", "))"
        )
    }

    // MARK: - Extractors

    private func extractUserDefaultsKeysFromSources() throws -> Set<String> {
        let files = RepoFiles.swiftFiles(under: "Sources")
        var externalConstants: [String: Set<String>] = [:]
        var fileTexts: [(path: String, text: String)] = []
        for file in files {
            let text = try RepoFiles.read(file)
            fileTexts.append((file, text))
            for (qualified, values) in Self.extractQualifiedStringConstants(from: text) {
                externalConstants[qualified, default: []].formUnion(values)
            }
        }
        var found: Set<String> = []
        for (file, text) in fileTexts {
            let touchesStorage = text.contains("UserDefaults")
                || text.contains("defaults.")
                || text.contains("PersistedJsonStore")
                || text.contains("@AppStorage")
                || file.hasSuffix("ConnectionStore+Preferences.swift")
            guard touchesStorage else { continue }
            found.formUnion(Self.extractUserDefaultsKeys(from: text, externalConstants: externalConstants))
        }
        return found
    }

    static func extractUserDefaultsKeys(from source: String, externalConstants: [String: Set<String>]) -> Set<String> {
        let constants = extractStringConstants(from: source)
        let lines = source.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        var keys: Set<String> = []
        var strippedLines: [String] = []
        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard !trimmed.hasPrefix("//") else { continue }
            strippedLines.append(line)
            // Direct `defaults.*(forKey: ...)` or map helper `named: ...`
            for match in line.matches(of: #/(?:forKey|named):\s*("([^"]+)"|([A-Za-z_][A-Za-z0-9_.]*))/#) {
                insertMatchedKey(literal: match.2, ref: match.3, local: constants, external: externalConstants, into: &keys)
            }
            // SwiftUI `@AppStorage(...)`
            for match in line.matches(of: #/@AppStorage\(\s*(?:wrappedValue:[^,]+,\s*)?("([^"]+)"|([A-Za-z_][A-Za-z0-9_.]*))/#) {
                insertMatchedKey(literal: match.2, ref: match.3, local: constants, external: externalConstants, into: &keys)
            }
            // Prefix-based dynamic keys (e.g. `deadzone:` via `keyPrefix` + `key(for:)`)
            if line.contains("keyPrefix"), let prefixes = constants["keyPrefix"] {
                keys.formUnion(prefixes)
            }
        }
        // Single-line and multi-line `PersistedJsonStore.loadDefaults[String](..., key: ...)`
        let joined = strippedLines.joined(separator: "\n")
        let persistedKeyPattern = #/PersistedJsonStore\.loadDefaults(?:String)?\([^)]*\bkey:\s*("([^"]+)"|([A-Za-z_][A-Za-z0-9_.]*))/#
        for match in joined.matches(of: persistedKeyPattern) {
            insertMatchedKey(literal: match.2, ref: match.3, local: constants, external: externalConstants, into: &keys)
        }
        return keys
    }

    private static func insertMatchedKey(
        literal: Substring?,
        ref: Substring?,
        local: [String: Set<String>],
        external: [String: Set<String>],
        into keys: inout Set<String>
    ) {
        if let literal {
            let value = String(literal)
            if !value.contains(#"\("#) {
                keys.insert(value)
            }
        } else if let ref {
            keys.formUnion(resolveConstants(String(ref), local: local, external: external))
        }
    }

    private static func extractQualifiedStringConstants(from source: String) -> [String: Set<String>] {
        var result: [String: Set<String>] = [:]
        var typeStack: [(name: String, depth: Int)] = []
        var braceDepth = 0
        for rawLine in source.split(separator: "\n") {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            guard !line.hasPrefix("//") else { continue }
            if let typeMatch = line.firstMatch(of: #/\b(?:enum|struct|class|actor|extension)\s+([A-Za-z_][A-Za-z0-9_]*)/#),
               line.contains("{")
            {
                typeStack.append((String(typeMatch.1), braceDepth + 1))
            }
            if let match = line.firstMatch(of: #/\blet\s+([A-Za-z_][A-Za-z0-9_]*)\s*=\s*"([^"]+)"/#) {
                let name = String(match.1)
                let value = String(match.2)
                if !value.contains(#"\("#), !typeStack.isEmpty {
                    let full = typeStack.map(\.name).joined(separator: ".") + ".\(name)"
                    result[full, default: []].insert(value)
                    if let inner = typeStack.last?.name {
                        result["\(inner).\(name)", default: []].insert(value)
                    }
                }
            }
            for ch in line {
                if ch == "{" {
                    braceDepth += 1
                } else if ch == "}" {
                    braceDepth = max(0, braceDepth - 1)
                    while let top = typeStack.last, top.depth > braceDepth {
                        typeStack.removeLast()
                    }
                }
            }
        }
        return result
    }

    static func extractDocumentedPreferenceKeys(from markdown: String) -> Set<String> {
        guard let start = markdown.range(of: "### 2.1 Stays on your Mac") else { return [] }
        let afterStart = markdown[start.upperBound...]
        let end = afterStart.range(of: "\n### ")?.lowerBound ?? afterStart.endIndex
        let section = afterStart[..<end]

        var keys: Set<String> = []
        for rawLine in section.split(separator: "\n") {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            guard line.hasPrefix("|"), !line.hasPrefix("|---"), !line.hasPrefix("| Setting") else { continue }
            let columns = line.split(separator: "|", omittingEmptySubsequences: false)
            guard columns.count >= 3 else { continue }
            let settingCol = String(columns[1])
            for match in settingCol.matches(of: #/`([^`]+)`/#) {
                let token = String(match.1)
                // Skip filesystem path rows (non-UserDefaults files).
                if token.hasPrefix("~/") || token.contains("/") {
                    continue
                }
                // Normalize parameterized prefix tokens like `deadzone:<controller>` -> `deadzone:`.
                if let angle = token.firstIndex(of: "<") {
                    keys.insert(String(token[..<angle]))
                } else {
                    keys.insert(token)
                }
            }
        }
        return keys
    }

    private static func extractStringConstants(from source: String) -> [String: Set<String>] {
        var result: [String: Set<String>] = [:]
        for rawLine in source.split(separator: "\n") {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            guard !line.hasPrefix("//") else { continue }
            if let match = line.firstMatch(of: #/\blet\s+([A-Za-z_][A-Za-z0-9_]*)\s*=\s*"([^"]+)"/#) {
                let value = String(match.2)
                guard !value.contains(#"\("#) else { continue }
                result[String(match.1), default: []].insert(value)
            }
        }
        return result
    }

    private static func extractStaticStringConstants(from source: String) -> [String: Set<String>] {
        var result: [String: Set<String>] = [:]
        for rawLine in source.split(separator: "\n") {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            guard !line.hasPrefix("//") else { continue }
            if let match = line.firstMatch(of: #/\bstatic\s+let\s+([A-Za-z_][A-Za-z0-9_]*)\s*=\s*"([^"]+)"/#) {
                let value = String(match.2)
                guard !value.contains(#"\("#) else { continue }
                result[String(match.1), default: []].insert(value)
            }
        }
        return result
    }

    private static func resolveConstants(
        _ token: String,
        local: [String: Set<String>],
        external: [String: Set<String>]
    ) -> Set<String> {
        if let values = external[token] {
            return values
        }
        if let values = local[token] {
            return values
        }
        if let dot = token.lastIndex(of: ".") {
            let tail = String(token[token.index(after: dot)...])
            if let values = local[tail] {
                return values
            }
        }
        return []
    }
}
