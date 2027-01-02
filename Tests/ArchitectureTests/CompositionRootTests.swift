// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Foundation
import XCTest

/// What the app's own start does and no unit test runs, since it names what is the user's.
final class CompositionRootTests: XCTestCase {

    private func start() throws -> Substring {
        let source = try RepoFiles.read("Sources/DishEngine/AppContainer.swift")
        let start = try XCTUnwrap(source.range(of: "package convenience init("), "the app's own start")
        return source[start.upperBound...]
    }

    /// An argument the start leaves out still compiles, every test stays green, and the app sees no controller,
    /// finds no PC or never looks for an update.
    func testTheStartNamesEveryArgumentThatHasADefault() throws {
        let source = try RepoFiles.read("Sources/DishEngine/AppContainer.swift")
        let parameters = try XCTUnwrap(source.firstMatch(of: #/\n    init\(\n(.+?)\n    \) \{/#.dotMatchesNewlines())).1
        let arguments = try XCTUnwrap(start().firstMatch(of: #/self\.init\(\n(.+?)\n        \)\n/#.dotMatchesNewlines())).1
        let names = { (lines: [Substring]) in Set(lines.map { $0.drop { $0 == " " }.prefix { $0 != ":" } }) }
        let optional = names(parameters.split(separator: "\n").filter { $0.contains(" = ") })
        XCTAssertEqual(
            optional.subtracting(names(arguments.split(separator: "\n"))),
            ["approvalPolling", "clock", "machine", "ticker"],
            "the app runs on what these fall back on"
        )
    }

    /// A store that is built earlier may read its name as it is made, and a copied Mac would go by the
    /// first Mac's name for the whole run.
    func testTheInstallsIdentityIsSettledBeforeAnythingThatReadsItIsBuilt() throws {
        let start = try start()
        XCTAssertEqual(Self.preSettleViolations(in: start), [])
        let earlyPref = "        let p = AppPreferenceStores(defaults: defaults)\n        let s = InstallIdentity().settle()\n"
        XCTAssertFalse(Self.preSettleViolations(in: earlyPref[...]).isEmpty, "store before settle must fail")
        let earlyRead = "        _ = defaults.string(forKey: \"deviceId\")\n        let s = InstallIdentity().settle()\n"
        XCTAssertFalse(Self.preSettleViolations(in: earlyRead[...]).isEmpty, "direct deviceId read before settle must fail")
    }

    /// The launch check plants the names of another Mac under the keys the stores read
    /// and verifies that none survives after restart.
    func testTheLaunchCheckKnowsWhatADeviceGoesBy() throws {
        let script = try RepoFiles.read("scripts/launch-smoke.sh")
        XCTAssertEqual(Self.launchSmokeViolations(in: script), [])
        let emptied = script.replacingOccurrences(of: #"preferences write "$DOMAIN" "$name" "$OTHER_MACS""#, with: ":")
        XCTAssertFalse(Self.launchSmokeViolations(in: emptied).isEmpty, "emptying the plant loop must fail")
        let verifyHeader = #"if [ "$(preferences read "$DOMAIN" "$name" 2> /dev/null || true)" = "$OTHER_MACS" ]; then"#
        let unchecked = script.replacingOccurrences(of: verifyHeader, with: "if false; then")
        XCTAssertFalse(Self.launchSmokeViolations(in: unchecked).isEmpty, "emptying the verify loop must fail")
        XCTAssertTrue(try RepoFiles.read("Sources/DishEngine/Network/ConnectionStore.swift").contains(#"deviceIdKey = "deviceId""#))
        let hosts = try RepoFiles.read("Sources/DishEngine/Moonlight/MoonlightHostStore.swift")
        XCTAssertTrue(hosts.contains(#"uniqueIdKey = "moonlight_uniqueid""#))
    }

    private static func preSettleViolations(in start: Substring) -> [String] {
        guard let settled = start.range(of: ").settle()") else { return ["missing ).settle()"] }
        let before = String(start[..<settled.lowerBound])
        let forbiddenBeforeSettle = [
            "ConnectionStore(", "MoonlightHostStore(", "MoonlightGateway(",
            "AppPreferenceStores(", "AppContainerFactory.", "deviceId", "moonlight_uniqueid"
        ]
        var problems = forbiddenBeforeSettle.filter { before.contains($0) }.map { "\($0) appears before settle()" }
        for requiredAfter in ["ConnectionStore(", "MoonlightHostStore(", "MoonlightGateway("]
            where start[settled.upperBound...].range(of: requiredAfter) == nil
        {
            problems.append("missing \(requiredAfter) after settle()")
        }
        return problems
    }

    private static func launchSmokeViolations(in script: String) -> [String] {
        var problems: [String] = []
        if !script.contains(#"DEVICE_NAMES="deviceId moonlight_uniqueid""#) {
            problems.append("missing DEVICE_NAMES declaration")
        }
        let plantLoop = #"(?s)for name in \$DEVICE_NAMES;\s*do\s+preferences write "\$DOMAIN" "\$name" "\$OTHER_MACS"\s+done"#
        if script.range(of: plantLoop, options: .regularExpression) == nil {
            problems.append("missing or emptied DEVICE_NAMES planting loop")
        }
        let verifyLoop = [
            #"(?s)for name in \$DEVICE_NAMES;\s*do\s+if \[ "\$\(preferences read "\$DOMAIN" "\$name"[^)]*\)" = "\$OTHER_MACS" \]; then"#,
            #".*?exit 1\s+fi\s+done"#
        ].joined()
        if script.range(of: verifyLoop, options: .regularExpression) == nil {
            problems.append("missing or emptied DEVICE_NAMES verification loop")
        }
        return problems
    }
}
