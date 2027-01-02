// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishTestSupport
import Foundation
import XCTest
@testable import Dish

/// Deterministic fuzz-corpus regression and cross-client golden vectors for
/// `DeepLinkRouter` (duplicate query params, malformed percent-encoding, CRLF).
final class DeepLinkFuzzCorpusTests: XCTestCase {

    func testDeepLinkGoldenEdgeVectors() throws {
        // Duplicate query params: deterministic last-wins without crash, zero auto-mutation.
        let dupUrl = try XCTUnwrap(URL(string: "dish://custom-connection?host=first.local&host=second.local&protocol=moonlight&port=47989"))
        XCTAssertEqual(
            routeDeepLink(dupUrl),
            .customConnection(proto: .moonlight, prefillAddress: "second.local", prefillUdpPort: "47989")
        )

        // Malformed percent-encoding and non-dish schemes safely rejected or sanitized.
        let badScheme = try XCTUnwrap(URL(string: "https://evil.example/custom-connection?host=1.2.3.4"))
        XCTAssertNil(routeDeepLink(badScheme))
        if let rawBadPct = URL(string: "dish://custom-connection?host=%25ZZ&port=-1") {
            let action = routeDeepLink(rawBadPct)
            XCTAssertEqual(action, .customConnection(proto: .satellite, prefillAddress: "%ZZ", prefillUdpPort: "-1"))
        }

        // Unknown-ID calm fallback guarantees.
        let missingCtrl = resolveDeepLinkRequest(
            .showPage(.controller(slotId: "gone")),
            knownSlotIds: ["slot-1"],
            knownConnectionIds: ["pc-1"]
        )
        XCTAssertEqual(missingCtrl, ResolvedDeepLink(request: .showDestination(.controllers), notice: .controllerNotFound))
        let missingPc = resolveDeepLinkRequest(
            .showPage(.pcDetail(connectionId: "gone")),
            knownSlotIds: ["slot-1"],
            knownConnectionIds: ["pc-1"]
        )
        XCTAssertEqual(missingPc, ResolvedDeepLink(request: .showDestination(.connections), notice: .pcNotFound))
    }

    func testFiveThousandDeterministicDeepLinkMutationsNeverCrash() {
        let seed = PropGen.defaultSeed() ^ 0xDEE9_114C
        var gen = PropGen(seed: seed)
        let routes = [
            "", "home", "bindings", "binding", "controllers", "controller",
            "connections", "pc", "settings", "diagnostics", "setup", "scan", "custom-connection", "evil"
        ]
        let parts = ["", "a", "slot-1", "pc-1", "..", "%ZZ", "a/b", "\r\n", "x?y=1"]
        let queries = [
            "",
            "?host=192.168.1.1&port=9876",
            "?host=a&host=b&protocol=auto",
            "?address=[::1]:9443&udpport=0",
            "?slot=s1&slot=",
            "?host=10.0.0.1%0d%0aInject:1"
        ]
        for _ in 0 ..< 5000 {
            let scheme = gen.nextInt(in: 0 ... 4) == 0 ? "https" : "dish"
            let raw = "\(scheme)://\(gen.pick(from: routes))/\(gen.pick(from: parts))\(gen.pick(from: queries))"
            if let url = URL(string: raw), let action = routeDeepLink(url), case let .navigate(req) = action {
                _ = deepLinkTargetSlotId(req)
                _ = resolveDeepLinkRequest(req, knownSlotIds: ["slot-1"], knownConnectionIds: ["pc-1"])
            }
        }
    }
}
