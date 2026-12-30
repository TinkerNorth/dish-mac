// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishKernelProbes
import XCTest
@testable import DishEngine

/// The telemetry the Home and Controllers footers and the wire line read:
/// every report the processor publishes is an event, every report the
/// router hands a sink is a send, and the source turns the counts into
/// rates while a page that shows them is on screen.
@MainActor
final class InputTelemetryTests: XCTestCase {

    private let ticker = ManualTicker()

    func testEveryPublishedReportIsAnEventOfItsPad() {
        let processor = GamepadInputProcessor()
        processor.publish(deviceId: "a", state: GamepadReport())
        processor.publish(deviceId: "a", state: GamepadReport())
        processor.publish(deviceId: "b", state: GamepadReport())
        XCTAssertEqual(processor.tallySnapshot().reports, ["a": 2, "b": 1])
    }

    func testEveryAdmittedMotionSampleCountsAndAThinnedOneDoesNot() {
        let processor = GamepadInputProcessor()
        let sample = MotionSample(gyroX: 0, gyroY: 0, gyroZ: 0, accelX: 0, accelY: 0, accelZ: 0)
        processor.publishMotion(deviceId: "a", sample: sample, nowNs: 1_000_000_000)
        processor.publishMotion(deviceId: "a", sample: sample, nowNs: 1_000_000_001)
        processor.publishMotion(deviceId: "a", sample: sample, nowNs: 1_010_000_000)
        XCTAssertEqual(processor.tallySnapshot().motion, ["a": 2])
    }

    func testOnlyARoutedReportIsASend() {
        let processor = GamepadInputProcessor()
        let routing = InputRouting()
        processor.publish(deviceId: "unbound", state: GamepadReport())
        XCTAssertEqual(processor.sent.current(), 0, "a pad with no route sends nothing")
        var snapshot = RoutingSnapshot()
        snapshot.bySlot["pad"] = Route(sink: DiscardingSink(), flags: ForwardingFlags())
        routing.publish(snapshot, to: processor)
        processor.publish(deviceId: "pad", state: GamepadReport())
        XCTAssertEqual(processor.sent.current(), 1)
        XCTAssertNotNil(routing.table.get("pad"), "the cold table holds the same snapshot")
    }

    func testTheRatesAreTheCountsOverTheInterval() {
        var rates = TelemetryRates()
        let first = rates.sample(InputCounts(reports: ["a": 0], motion: ["a": 0], sends: 0), nowUs: 0)
        XCTAssertEqual(first, InputTelemetry(pads: ["a": PadRates(reportHz: 0, motionHz: 0)]), "the first sample anchors")
        let second = rates.sample(InputCounts(reports: ["a": 250], motion: ["a": 100], sends: 250), nowUs: 1_000_000)
        XCTAssertEqual(second.eventsPerSecond, 250)
        XCTAssertEqual(second.sendsPerSecond, 250)
        XCTAssertEqual(second.totalSent, 250)
        XCTAssertEqual(second.pads["a"], PadRates(reportHz: 250, motionHz: 100))
    }

    func testAPadThatLeftDropsOutOfTheRates() {
        var rates = TelemetryRates()
        _ = rates.sample(InputCounts(reports: ["a": 0, "b": 0], motion: [:], sends: 0), nowUs: 0)
        let next = rates.sample(InputCounts(reports: ["a": 10], motion: [:], sends: 0), nowUs: 1_000_000)
        XCTAssertNil(next.pads["b"])
        XCTAssertEqual(next.pads["a"]?.reportHz, 10)
    }

    func testAPadReportsWhileItsCountMovesAndItsFirstSampleIsTheBaseline() {
        var rates = TelemetryRates()
        XCTAssertEqual(rates.sample(InputCounts(reports: ["a": 5, "b": 9]), nowUs: 0).reporting, [], "a baseline lights nothing")
        XCTAssertEqual(rates.activity(["a": 6, "b": 9]), ["a"])
        XCTAssertEqual(rates.activity(["a": 6, "b": 9]), [], "still pads go dark")
        XCTAssertEqual(rates.sample(InputCounts(reports: ["a": 6, "b": 12]), nowUs: 1_000_000).reporting, ["b"])
    }

    func testTheQuarterSecondTicksPublishOnlyTheActivityAndEveryFourthTheRates() {
        let source = TelemetrySource(ticker: ticker)
        var counts = InputCounts(reports: ["a": 0])
        var ridden = 0
        source.use(counts: { counts }, clockUs: { 0 })
        source.useTick { ridden += 1 }
        source.show()
        counts.reports["a"] = 3
        ticker.advance(by: 0.249)
        XCTAssertEqual(source.state.reporting, [])
        ticker.advance(by: 0.001)
        XCTAssertEqual(source.state.reporting, ["a"])
        XCTAssertEqual(ridden, 1, "a quarter tick rides nothing")
        ticker.advance(by: 0.5)
        XCTAssertEqual(source.state.reporting, [])
        XCTAssertEqual(ridden, 1)
        ticker.advance(by: 0.25)
        XCTAssertEqual(ridden, 2, "the fourth tick is the rates'")
    }

    func testTheSourceTicksWhileAPageShowsAndStopsWhenTheLastLeaves() {
        let source = TelemetrySource(ticker: ticker)
        XCTAssertFalse(source.isTicking)
        source.show()
        source.show()
        XCTAssertTrue(source.isTicking)
        source.hide()
        XCTAssertTrue(source.isTicking, "another page still shows")
        source.hide()
        XCTAssertFalse(source.isTicking)
        source.hide()
        XCTAssertFalse(source.isTicking, "an extra hide never goes below none")
    }

    func testARefreshReadsTheCountsThroughTheProvider() {
        let source = TelemetrySource(ticker: ticker)
        var counts = InputCounts(reports: ["a": 0], motion: [:], sends: 0)
        var now: UInt64 = 0
        source.use(counts: { counts }, clockUs: { now })
        source.refresh()
        counts = InputCounts(reports: ["a": 60], motion: [:], sends: 60)
        now = 1_000_000
        source.refresh()
        XCTAssertEqual(source.state.eventsPerSecond, 60)
        XCTAssertEqual(source.state.totalSent, 60)
    }
}

/// A sink that takes every stream and keeps nothing.
private final class DiscardingSink: InputSink, Sendable {
    func sendReport(_: GamepadReport) {}
    func sendMotion(_: MotionSample, timestampDeltaUs _: UInt32) {}
    func sendTouchpad(sample _: TouchpadSample, eventTimeMs _: UInt32, scrollV _: Int16) {}
    func sendBattery(level _: UInt8, status _: BatteryStatus) {}
}
