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
