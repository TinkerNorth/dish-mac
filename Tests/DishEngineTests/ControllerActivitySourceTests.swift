// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishKernelProbes
import Foundation
import XCTest
@testable import DishEngine

@MainActor
final class ControllerActivitySourceTests: XCTestCase {

    private var lastInput: Int64 = 0
    private var now: Int64 = 0
    private var timeout: Int64 = 5 * 60 * 1000
    private let ticker = ManualTicker()

    private func makeSource() -> ControllerActivitySource {
        ControllerActivitySource(
            lastInputMs: { [self] in lastInput },
            timeoutMs: { [self] in timeout },
            now: { [self] in now },
            ticker: ticker
        )
    }

    func testTheInitialValueReadsTheWindowAtConstruction() {
        lastInput = 1000
        now = 1500
        XCTAssertTrue(makeSource().state)
        now = 1000 + timeout
        XCTAssertFalse(makeSource().state)
    }

    func testATickMovesTheStateOnlyWhenTheWindowFlips() {
        lastInput = 1000
        now = 1500
        let source = makeSource()
        var emissions: [Bool] = []
        let subscription = source.statePublisher.dropFirst().sink { emissions.append($0) }
        defer { subscription.cancel() }
        now = 2000
        source.tick()
        XCTAssertEqual(emissions, [], "still inside the window: no emission")
        now = 1000 + timeout
        source.tick()
        XCTAssertEqual(emissions, [false])
        lastInput = now
        source.tick()
        XCTAssertEqual(emissions, [false, true], "new input re-arms the window")
    }

    func testAStartedSourceReadsTheWindowEverySecondUntilItIsStopped() {
        lastInput = 1000
        now = 1500
        let source = makeSource()
        source.start()
        now = 1000 + timeout
        ticker.advance(by: 0.9)
        XCTAssertTrue(source.state)
        ticker.advance(by: 0.1)
        XCTAssertFalse(source.state)
        source.stop()
        XCTAssertEqual(ticker.activeCount, 0)
    }

    func testAShorterTimeoutExpiresSooner() {
        lastInput = 0
        now = 90000
        let source = makeSource()
        XCTAssertTrue(source.state)
        timeout = 60000
        source.tick()
        XCTAssertFalse(source.state)
    }

    func testTheUptimeClockIsMonotonicMilliseconds() {
        let first = uptimeMs()
        let second = uptimeMs()
        XCTAssertGreaterThanOrEqual(second, first)
        XCTAssertGreaterThan(first, 0)
    }

    func testWakePipelineStaysIdleOnFreshBootBeforeAnyPadInput() {
        let suiteName = "dish.wake.\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suiteName) else {
            return XCTFail("could not create isolated defaults")
        }
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = ConnectionStore(defaults: defaults, keyStore: InMemoryKeyStore())
        let emptyDiscovery = WifiConnectionManager.DiscoveryPaths {
            WifiConnectionManager.ScanResult(broadcast: [], mdns: [], localNetworkDenied: false)
        }
        let wifi = WifiConnectionManager(store: store, discovery: emptyDiscovery)
        let moonlight = MoonlightConnectionManager(
            store: MoonlightHostStore(defaults: defaults),
            gateway: MoonlightGateway(identity: nil, pins: store.pinVault),
            identity: nil,
            discover: { [] }
        )
        let hub = ConnectionHub(wifi: wifi, store: store, moonlight: moonlight, ticker: ticker)
        let processor = GamepadInputProcessor()
        let keepAwake = KeepAwakePreferenceStore(defaults: defaults)
        var nowMs: Int64 = 60000
        let pipeline = WakePipeline(
            hub: hub,
            processor: processor,
            keepAwake: keepAwake,
            inhibitor: TestWakeInhibitor(),
            ticker: ticker,
            now: { nowMs }
        )

        pipeline.start()
        XCTAssertFalse(pipeline.activity.isTicking, "activity timer must stay stopped while idle")
        XCTAssertFalse(pipeline.activity.state, "fresh boot uptime (< 5 min) must stay idle before any controller input")

        processor.lastInputMs.set(Int(nowMs))
        pipeline.activity.tick()
        XCTAssertTrue(pipeline.activity.state, "first controller input activates the keep-awake window")

        nowMs += Int64(keepAwake.state.idleTimeoutMinutes) * 60000
        pipeline.activity.tick()
        XCTAssertFalse(pipeline.activity.state, "window expires after idleTimeoutMinutes without input")
    }
}

private final class TestWakeInhibitor: WakeInhibitor {
    private(set) var held: KeepAwakeReach = .none

    func hold(_ reach: KeepAwakeReach, reason _: String) {
        held = reach
    }

    func release() {
        held = .none
    }
}
