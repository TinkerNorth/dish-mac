// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import XCTest
@testable import DishEngine

final class ScreenAudioPlayerTests: XCTestCase {

    private final class Port: ScreenAudioOutputPort {
        func start() -> Bool {
            true
        }

        func stop() {}
    }

    private func player(_ open: @escaping ScreenAudioOutputFactory) -> ScreenAudioPlayer {
        ScreenAudioPlayer(channels: 8, outputFactory: open, routeMonitor: InertOutputRouteMonitor(), probedHardwareChannels: 8)
    }

    func testASurroundOutputThatRefusesLeavesTheStereoRingPlaying() {
        let asked = TestLockedBox<[Int]>([])
        let player = player { ring in
            asked.mutate { $0.append(ring.channels) }
            return ring.channels == 2 ? Port() : nil
        }
        defer { player.stop() }
        XCTAssertTrue(player.start {})
        XCTAssertEqual(asked.get(), [8, 2])
        XCTAssertEqual(player.ring.channels, 2, "the decoder now fills the ring that is played")
        XCTAssertEqual(player.healthSnapshot().outputChannels, 2)
    }

    func testAnOutputThatTakesSurroundIsAskedOnceAndOneThatTakesNothingIsNotPlaying() {
        let surround = player { _ in Port() }
        defer { surround.stop() }
        XCTAssertTrue(surround.start {})
        XCTAssertEqual(surround.ring.channels, 8)
        let refused = player { _ in nil }
        XCTAssertFalse(refused.start {})
        XCTAssertFalse(refused.isRunning)
    }
}
