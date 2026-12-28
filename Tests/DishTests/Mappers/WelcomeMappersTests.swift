// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import XCTest
@testable import Dish

/// Verifies the two-page multi-protocol first-run Welcome (D-98, D-102):
/// Page 0 introduces streaming & controllers across Satellite/Sunshine/Apollo/Wolf/Punktfunk
/// with the dish mark and Satellite download link; Page 1 mounts the live Fast-Track onboarding view.
final class WelcomeMappersTests: XCTestCase {

    func testTheFirstPageIntroducesMultiProtocolDishUnderItsMarkWithNoWayBack() {
        let state = welcomeState(page: 0)
        XCTAssertEqual(state.eyebrow, "Welcome")
        XCTAssertEqual(state.title, "Play your PC on this Mac")
        XCTAssertTrue(state.body.contains("Satellite"))
        XCTAssertTrue(state.body.contains("Sunshine"))
        XCTAssertFalse(state.body.contains("plugged into this PC"))
        XCTAssertTrue(state.showsMark)
        XCTAssertFalse(state.showsFastTrack)
        XCTAssertEqual(
            state.download,
            WelcomeLink(title: "Open download page", url: URL(string: "https://dish.tinkernorth.com/downloads/satellite"))
        )
        XCTAssertNil(state.back)
        XCTAssertNil(state.previousPage)
        XCTAssertEqual(state.primary, "Next")
        XCTAssertEqual(state.nextPage, 1)
        XCTAssertEqual(state.skip, "Skip")
    }

    func testTheSecondPageMountsFastTrackOnboardingAndFinishes() {
        let state = welcomeState(page: 1)
        XCTAssertEqual(state.title, "Find your PC")
        XCTAssertFalse(state.showsMark)
        XCTAssertTrue(state.showsFastTrack)
        XCTAssertNil(state.download)
        XCTAssertEqual(state.back, "Back")
        XCTAssertEqual(state.previousPage, 0)
        XCTAssertEqual(state.primary, "Finish")
        XCTAssertNil(state.nextPage)
    }

    func testTheDotsLightThePageOnScreenAndMarkThePassedOnes() {
        XCTAssertEqual(welcomeState(page: 0).dots.map(\.phase), [.current, .upcoming])
        XCTAssertEqual(welcomeState(page: 1).dots.map(\.phase), [.done, .current])
    }

    func testAPageOutOfRangeIsClampedToTheTwoThereAre() {
        XCTAssertEqual(welcomeState(page: -1).page, 0)
        XCTAssertEqual(welcomeState(page: 9).page, 1)
    }
}
