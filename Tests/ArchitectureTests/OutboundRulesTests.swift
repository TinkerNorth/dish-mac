// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Foundation
import XCTest

/// Every request leaves by a door of `Outbound`, where the proxy, the budget and the cookies are
/// settled once. A connection made anywhere else would settle them again, or forget to.
final class OutboundRulesTests: XCTestCase {

    private static let owner = "Sources/DishEngine/Network/Outbound.swift"
    /// A connection or a session of one's own, and the idle timer that reads like a deadline.
    private static let ownDoor = [
        #"\bNWConnection\(|\bURLSession\(|URLSessionConfiguration"#,
        #"\bURLSession(?: =)? ?\.shared|\.timeoutInterval\b"#
    ].joined(separator: "|")

    func testNoConnectionIsConfiguredOutsideItsOwner() throws {
        for file in RepoFiles.swiftFiles(under: "Sources") where file != Self.owner {
            let offenders = try RepoFiles.offendingLines(in: file, where: Self.opensADoorOfItsOwn)
            XCTAssertEqual(offenders, [], "ask \(Self.owner) for it")
        }
    }

    func testTheRuleCatchesEachWayRoundTheOwner() {
        let around = [
            "        let connection = NWConnection(to: endpoint, using: .tcp)",
            "        session = URLSession(configuration: cfg, delegate: nil, delegateQueue: nil)",
            "        let cfg = URLSessionConfiguration.ephemeral",
            "    init(session: URLSession = .shared, url: URL) {",
            "            req.timeoutInterval = timeout"
        ]
        for line in around {
            XCTAssertTrue(Self.opensADoorOfItsOwn(line), line)
        }
        let through = [
            "        session = Outbound.satelliteSession(budget: budget, pins: pinVerifier)",
            "        self.init(transport: URLSessionHTTPTransport(pinVerifier: pinVerifier))",
            "    private let connection: NWConnection",
            "        // One `URLSession(` per budget."
        ]
        for line in through {
            XCTAssertFalse(Self.opensADoorOfItsOwn(line), line)
        }
    }

    private static func opensADoorOfItsOwn(_ line: String) -> Bool {
        !line.trimmingCharacters(in: .whitespaces).hasPrefix("//") && line.range(of: ownDoor, options: .regularExpression) != nil
    }
}
