// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishKernelProbes
import GameController
import XCTest
@testable import DishEngine

/// When a pad's battery is read: the heartbeat on both input paths, and the
/// charging watch that runs beside it while something streams.
@MainActor
final class ControllerBatteryMonitorTests: XCTestCase {

    private let ticker = ManualTicker()
    private let reads = TestLockedBox(0)
    private let controller = GCController.withExtendedGamepad()

    private func makeMonitor() -> ControllerBatteryMonitor {
        let reads = reads
        let readTheMac: @Sendable () -> PadBattery = {
            reads.mutate { $0 += 1 }
            return PadBattery(level: 50, status: .discharging)
        }
        return ControllerBatteryMonitor(processor: GamepadInputProcessor(), hostBattery: readTheMac, ticker: ticker)
    }

    /// Moves the ticker and counts the beats since the start: each reads the Mac's battery once, on the monitor's queue.
    private func beats(of monitor: ControllerBatteryMonitor, after seconds: TimeInterval) -> Int {
        ticker.advance(by: seconds)
        monitor.batteryWorkQueue.sync {}
        return reads.get()
    }

    private func assertBeatsAfterOneSecondThenEveryThirty(_ monitor: ControllerBatteryMonitor, line: UInt = #line) {
        reads.set(0)
        XCTAssertEqual([0.9, 0.1, 29.9, 0.1].map { beats(of: monitor, after: $0) }, [0, 1, 1, 2], line: line)
        monitor.cancelBatteryTimers("pad")
        XCTAssertEqual(ticker.activeCount, 0, line: line)
    }

    func testAPadGameControllerReadsBeatsAfterOneSecondThenEveryThirty() {
        let monitor = makeMonitor()
        monitor.startBatteryTimer(deviceId: "pad", controller: controller, showsSlot: true)
        assertBeatsAfterOneSecondThenEveryThirty(monitor)
    }

    func testADirectPadBeatsAfterOneSecondThenEveryThirty() throws {
        let monitor = makeMonitor()
        let wiring = HidPadWiring(processor: GamepadInputProcessor(), notify: { _, _ in }, battery: { _, _ in })
        let candidate = try DirectFixtures.candidate(DirectFixtures.gamepadProperties())
        monitor.startDirectBatteryHeartbeat("pad", lane: DirectFixtures.lane(candidate, slotId: "pad", wiring: wiring))
        assertBeatsAfterOneSecondThenEveryThirty(monitor)
    }

    func testTheChargingWatchReadsAfterFourSecondsThenEveryThreeAndOnlyWhileStreaming() {
        let monitor = makeMonitor()
        monitor.startBatteryTimer(deviceId: "pad", controller: controller, showsSlot: true)
        monitor.setStreamingActive(true, controllersById: ["pad": controller])
        XCTAssertEqual(beats(of: monitor, after: 3.9), 1, "the heartbeat's own first beat")
        XCTAssertEqual([0.1, 2.9, 0.1].map { beats(of: monitor, after: $0) }, [2, 2, 3])
        monitor.setStreamingActive(false, controllersById: ["pad": controller])
        XCTAssertEqual(beats(of: monitor, after: 20), 3, "nothing streams: only the heartbeat is left")
    }
}
