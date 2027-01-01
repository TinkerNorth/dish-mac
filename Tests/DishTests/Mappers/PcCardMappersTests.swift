// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishEngine
import XCTest
@testable import Dish

/// The PC card's words and its one action.
final class PcCardMappersTests: XCTestCase {

    private func card(_ live: LinkState, _ record: PairingRecord) -> HomePcCardModel {
        homePcCardModel(
            ConnectionSummary(id: "mid:den", name: "Den", address: "10.0.0.2", live: live, boundSlotId: nil, record: record),
            slots: []
        )
    }

    func testOnlyAPcThatTurnedThisMacAwayIsSaidToHaveForgottenIt() {
        let stranger = card(.found, .none)
        XCTAssertEqual(stranger.visual.statusText, "Found")
        XCTAssertEqual(stranger.visual.sessionValue, "Not paired yet")
        XCTAssertEqual(stranger.visual.action, PcTileVisual.ActionVisual(title: "Pair", prominent: true))
        XCTAssertEqual(stranger.commandSpec, PcCardCommandSpec(primary: .pair), "there is nothing to forget")

        let keyless = card(.found, .unpaired)
        XCTAssertEqual(keyless.visual, stranger.visual)
        XCTAssertEqual(keyless.commandSpec, PcCardCommandSpec(primary: .pair, canForget: true))

        let away = card(.saved, .unpaired)
        XCTAssertEqual(away.visual.statusText, "Offline")
        XCTAssertEqual(away.visual.sessionValue, "Asleep or off the network")
        XCTAssertNil(away.visual.action)
        XCTAssertEqual(away.commandSpec, PcCardCommandSpec(canForget: true))

        let refused = card(.stale, .refused)
        XCTAssertEqual(refused.visual.statusText, "Needs pairing")
        XCTAssertEqual(refused.visual.sessionValue, "The PC forgot this device")
        XCTAssertEqual(refused.visual.action, PcTileVisual.ActionVisual(title: "Pair again", prominent: true))
        XCTAssertEqual(refused.commandSpec, PcCardCommandSpec(primary: .pairAgain, canForget: true))
    }

    func testWakingPcCardShowsTonalCancelAndStillWaitingCopyAt15Seconds() {
        let sleeping = ConnectionSummary(
            id: "mid:den",
            name: "Den",
            address: "10.0.0.2",
            live: .saved,
            boundSlotId: nil,
            macAddress: "AA:BB:CC:DD:EE:FF",
            record: .paired
        )
        let early = homePcCardModel(sleeping, slots: [], isWaking: true, wakeStillWaiting: false)
        XCTAssertEqual(early.visual.statusText, "Waking…")
        XCTAssertEqual(early.visual.sessionValue, "Reaching the PC")
        XCTAssertEqual(early.visual.action, PcTileVisual.ActionVisual(title: "Cancel", prominent: false))
        XCTAssertEqual(early.commandSpec, PcCardCommandSpec(primary: .cancel, canDisconnect: false, canForget: true))

        let prolonged = homePcCardModel(sleeping, slots: [], isWaking: true, wakeStillWaiting: true)
        XCTAssertEqual(prolonged.visual.statusText, "Waking…")
        XCTAssertEqual(prolonged.visual.sessionValue, "Still waiting for the PC")
        XCTAssertEqual(prolonged.visual.action, PcTileVisual.ActionVisual(title: "Cancel", prominent: false))
        XCTAssertEqual(prolonged.commandSpec, PcCardCommandSpec(primary: .cancel, canDisconnect: false, canForget: true))
    }
}
