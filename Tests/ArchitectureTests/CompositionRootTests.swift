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
        let settled = try XCTUnwrap(start.range(of: ").settle()")).upperBound
        for reader in ["ConnectionStore(", "MoonlightHostStore(", "MoonlightGateway("] {
            XCTAssertLessThan(settled, try XCTUnwrap(start.range(of: reader), reader).lowerBound, "\(reader) comes too early")
        }
    }

    /// The launch check plants the names of another Mac under the keys the stores read.
    func testTheLaunchCheckKnowsWhatADeviceGoesBy() throws {
        let script = try RepoFiles.read("scripts/launch-smoke.sh")
        XCTAssertTrue(script.contains(#"DEVICE_NAMES="deviceId moonlight_uniqueid""#))
        XCTAssertTrue(try RepoFiles.read("Sources/DishEngine/Network/ConnectionStore.swift").contains(#"deviceIdKey = "deviceId""#))
        let hosts = try RepoFiles.read("Sources/DishEngine/Moonlight/MoonlightHostStore.swift")
        XCTAssertTrue(hosts.contains(#"uniqueIdKey = "moonlight_uniqueid""#))
    }
}
