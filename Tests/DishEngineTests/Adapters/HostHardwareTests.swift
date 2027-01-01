// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishKernelProbes
import DishTestSupport
import Foundation
import GameController
import XCTest
@testable import DishEngine

/// The container takes its hardware from the value it is handed, and from nowhere else.
@MainActor
final class HostHardwareTests: XCTestCase {

    private func container(_ hardware: HostHardware) -> AppContainer {
        let defaults = makeDefaults()
        return AppContainer(
            store: ConnectionStore(defaults: defaults, keyStore: InMemoryKeyStore()),
            defaults: defaults,
            hardware: hardware,
            ticker: ManualTicker()
        )
    }

    func testAContainerListsThePadsOfItsOwnHardwareAlone() {
        let news = NotificationCenter()
        let first = GCController.withExtendedGamepad()
        let second = GCController.withExtendedGamepad()
        let playing = container(.only { hardware in
            hardware.controllers = [first]
            hardware.controllerNews = news
        })
        let bare = container(.none)
        XCTAssertEqual(playing.input.slots.count, 1)
        news.post(name: .GCControllerDidConnect, object: second)
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        XCTAssertEqual(playing.input.slots.count, 2, "its own news reaches it")
        XCTAssertEqual(bare.input.slots, [], "another container's pads are not its own")
    }

    /// One inhibitor would let the Play window release what a streaming pad still holds.
    func testTheKeepAwakeChainAndThePlayWindowHoldTheDisplayApart() {
        var made: [any WakeInhibitor] = []
        let container = container(.only { hardware in
            hardware.wakeInhibitor = {
                let inhibitor = FakeWakeInhibitor()
                made.append(inhibitor)
                return inhibitor
            }
        })
        XCTAssertEqual(made.count, 2)
        let window = container.screen.driver.mediaHost.displayWake
        window.setWindowState(visible: true, miniaturized: false)
        window.setReceivingPicture(true)
        XCTAssertEqual(made.map(\.held).filter { $0 == .systemAndDisplay }.count, 1)
    }

    func testTheViewerAsksForAsManyChannelsAsTheSoundOutputHas() {
        let container = container(.only { $0.soundOutput = SurroundOutput() })
        let viewer = container.screen.driver.mediaHost.viewerDescriptor(metrics: ScreenDisplayMetrics())
        XCTAssertEqual(viewer?.audio.preferredChannels, 8)
    }
}

private final class FakeWakeInhibitor: WakeInhibitor {
    private(set) var held = KeepAwakeReach.none

    func hold(_ reach: KeepAwakeReach, reason _: String) {
        held = reach
    }

    func release() {
        held = .none
    }
}

private struct SurroundOutput: AudioOutputInfoProviding {
    func currentOutputDeviceInfo() -> ScreenOutputDeviceInfo {
        ScreenOutputDeviceInfo(maxChannels: 8)
    }

    func maxOutputChannels() -> Int {
        8
    }
}
