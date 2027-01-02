// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishEngine
import XCTest
@testable import Dish

final class CustomConnectionMappersTests: XCTestCase {

    func testCustomConnectionFormVisualFollowsProtocolAndSubmittingState() {
        let satIdle = customConnectionFormVisual(proto: .satellite, draftAddress: "", isSubmitting: false)
        XCTAssertEqual(satIdle.title, "Custom connection")
        XCTAssertEqual(satIdle.connectLabel, "Connect")
        XCTAssertFalse(satIdle.canSubmit)
        XCTAssertTrue(satIdle.canCancel)
        XCTAssertTrue(satIdle.showsUdpSection)

        let satBusy = customConnectionFormVisual(proto: .satellite, draftAddress: "192.168.1.20", isSubmitting: true)
        XCTAssertEqual(satBusy.connectLabel, "Connecting…")
        XCTAssertFalse(satBusy.canSubmit)
        XCTAssertTrue(satBusy.canCancel, "D-84.1: Cancel stays enabled while submitting")

        let moonlight = customConnectionFormVisual(proto: .moonlight, draftAddress: "den-pc.local", isSubmitting: false)
        XCTAssertTrue(moonlight.canSubmit)
        XCTAssertFalse(moonlight.showsUdpSection)
        XCTAssertEqual(moonlight.defaultPortHint, "Default port 9443 for Satellite, 47989 for Moonlight")
    }

    func testCustomConnectionErrorTextHasNoEmDashOrExclamation() {
        let cases: [CustomConnectionOutcome] = [
            .validationFailed(.empty),
            .validationFailed(.unbracketedIpv6Port),
            .validationFailed(.invalidPort),
            .validationFailed(.invalidHost),
            .validationFailed(.ipv6Unsupported),
            .invalidUdpPort,
            .unreachable(host: "192.168.1.20", proto: .satellite, detail: "timeout"),
            .unreachable(host: "Den PC", proto: .moonlight, detail: "timeout")
        ]
        for outcome in cases {
            let text = customConnectionErrorText(outcome)
            XCTAssertNotNil(text)
            XCTAssertFalse(text?.contains("—") ?? true)
            XCTAssertFalse(text?.contains("!") ?? true)
        }
        XCTAssertEqual(
            customConnectionErrorText(.validationFailed(.ipv6Unsupported)),
            "Satellite requires an IPv4 address or local host name. Moonlight hosts support IPv6."
        )
        XCTAssertEqual(
            customConnectionErrorText(.unreachable(host: "Den PC", proto: .satellite, detail: "")),
            "Den PC didn’t answer. Check that Satellite is running and on the same network."
        )
        XCTAssertNil(customConnectionErrorText(.cancelled))
        XCTAssertEqual(customConnectionSubmitResult(.cancelled), .cancelled)
        XCTAssertEqual(customConnectionSubmitResult(.connectedOrUpdated), .succeeded)
        XCTAssertEqual(customConnectionSubmitResult(.openedPairing), .succeeded)
    }

    func testMacFileMenusAndButtonsFollowD83CasingAndEllipsisRules() {
        let words = L10n.app
        XCTAssertEqual(words.manageConnectionsMenu, "Manage Connections")
        XCTAssertEqual(words.customConnectionMenu, "Custom Connection")
        XCTAssertEqual(words.scanAgainMenu, "Scan Again")
        XCTAssertFalse(words.manageConnectionsMenu.contains("…"))
        XCTAssertFalse(words.customConnectionMenu.contains("…"))
        XCTAssertFalse(words.scanAgainMenu.contains("…"))
        XCTAssertEqual(words.addAConnection, "Add a connection")
        XCTAssertFalse(words.addAConnection.contains("…"))
        XCTAssertEqual(words.manageConnections, "Manage connections")
        XCTAssertFalse(words.manageConnections.contains("…"))
        XCTAssertEqual(words.customConnection, "Custom connection")
        XCTAssertFalse(words.customConnection.contains("…"))
        XCTAssertEqual(words.lookingForPcsOnYourNetwork, "Looking for PCs on your network…")
        XCTAssertEqual(words.searchingEllipsis, "Searching…")
        XCTAssertEqual(words.continueAction, "Continue")
        XCTAssertEqual(words.pair, "Pair")
        XCTAssertFalse(words.pair.contains("…"))
        XCTAssertEqual(words.getSatellite, "Get Satellite")
        XCTAssertFalse(words.getSatellite.contains("↗"))
        XCTAssertEqual(words.padAsType("DualSense", "Xbox"), "DualSense · as Xbox")
        XCTAssertFalse(words.padAsType("DualSense", "Xbox").contains("—"))
    }
}
