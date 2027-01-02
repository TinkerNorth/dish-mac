// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishKernelProbes
import DishTestSupport
import XCTest
@testable import DishEngine

/// D-117 / MAC-27: display sleep pauses Play rendering and display-wake assertions
/// without zeroing held controller inputs or tearing down live sessions; only system
/// sleep sends neutral reports and closes sessions.
@MainActor
final class AppLifecycleCoordinatorTests: XCTestCase {

    private final class RecordingSink: InputSink, @unchecked Sendable {
        private let reports = TestLockedBox<[GamepadReport]>([], name: "test.lifecycle.reports")

        var sent: [GamepadReport] {
            reports.get()
        }

        func sendReport(_ report: GamepadReport) {
            reports.mutate { $0.append(report) }
        }

        func sendMotion(_: MotionSample, timestampDeltaUs _: UInt32) {}
        func sendTouchpad(sample _: TouchpadSample, eventTimeMs _: UInt32, scrollV _: Int16) {}
        func sendBattery(level _: UInt8, status _: BatteryStatus) {}
    }

    func testDisplaySleepKeepsHeldInputsAndSessionsWhileSystemSleepZerosAndCloses() {
        let defaults = makeDefaults()
        let store = ConnectionStore(defaults: defaults, keyStore: InMemoryKeyStore())
        let container = AppContainer(store: store, defaults: defaults, ticker: ManualTicker())
        defer { container.shutdown() }

        let sink = RecordingSink()
        let feed = container.runtime.input.processor.feed(for: "pad-1")
        container.runtime.routing.publish(
            RoutingSnapshot(bySlot: ["pad-1": Route(sink: sink, flags: ForwardingFlags())]),
            to: container.runtime.input.processor
        )
        var held = GamepadReport()
        held.buttons = 0x1000
        held.lx = 24000
        feed.publish(held)
        XCTAssertEqual(sink.sent.count, 1)
        XCTAssertEqual(sink.sent.last?.buttons, 0x1000)

        container.coordinators.lifecycle.handleDisplaysDidSleep()
        XCTAssertTrue(container.coordinators.lifecycle.flags.lifecycleState.displaysAsleep)
        XCTAssertFalse(container.coordinators.lifecycle.flags.lifecycleState.systemAsleep)
        XCTAssertEqual(sink.sent.count, 1, "display sleep must NOT emit a zero report releasing held buttons/sticks")
        XCTAssertEqual(sink.sent.last?.buttons, 0x1000)

        container.coordinators.lifecycle.handleDisplaysDidWake()
        XCTAssertFalse(container.coordinators.lifecycle.flags.lifecycleState.displaysAsleep)
        XCTAssertEqual(sink.sent.count, 1)

        container.coordinators.lifecycle.prepareForSleep()
        XCTAssertTrue(container.coordinators.lifecycle.flags.lifecycleState.systemAsleep)
        XCTAssertEqual(sink.sent.count, 2, "real system sleep MUST emit a neutral zero report")
        XCTAssertEqual(sink.sent.last?.buttons, 0)
        XCTAssertEqual(sink.sent.last?.lx, 0)
    }
}
