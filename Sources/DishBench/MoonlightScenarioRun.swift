// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishEngine
import Foundation

/// S7, S9, and S10 on their own rig and loopback Moonlight host, the session up
/// for every rep: one or two pads' frames are timed from publish to the host's
/// decrypt, optionally while the host sends rumble and RGB-LED events back.
@MainActor
final class MoonlightScenarioRun {
    private static let startDelayNs: UInt64 = 20_000_000
    private static let settleNs: UInt64 = 200_000_000

    private let scenario: BenchScenario
    private let options: BenchOptions
    private let timer: TimerCalibration
    private let host: LoopbackMoonlightHost
    private let rig: MoonlightPathRig

    /// The host started and a session brought up on it, with every scenario pad announced.
    static func connect(scenario: BenchScenario, options: BenchOptions, timer: TimerCalibration) async throws -> MoonlightScenarioRun {
        let host = try LoopbackMoonlightHost(capacity: options.arrivalCapacity)
        host.start()
        do {
            let rig = try await MoonlightPathRig.connect(to: host, pads: scenario.inputPads)
            return MoonlightScenarioRun(scenario: scenario, options: options, timer: timer, host: host, rig: rig)
        } catch {
            host.stop()
            throw error
        }
    }

    private init(
        scenario: BenchScenario,
        options: BenchOptions,
        timer: TimerCalibration,
        host: LoopbackMoonlightHost,
        rig: MoonlightPathRig
    ) {
        self.scenario = scenario
        self.options = options
        self.timer = timer
        self.host = host
        self.rig = rig
    }

    func run() async -> ScenarioResult {
        let result = await runReps(scenario, options: options) { await runRep(secs: $0) }
        rig.close()
        host.stop()
        return result
    }

    private func runRep(secs: Double) async -> RepResult {
        host.clear()
        resetLockCounts()
        let feedbackBefore = rig.feedback
        let durationNs = UInt64(secs * Double(PaceSchedule.nsPerSecond))
        let startNs = benchNow() + Self.startDelayNs
        let group = DispatchGroup()
        var streams = RepStreams()
        for pad in 0 ..< scenario.inputPads {
            startPad(pad, startNs: startNs, durationNs: durationNs, group: group, into: &streams)
        }
        if scenario.feedback {
            startHostEvents(startNs: startNs, durationNs: durationNs, group: group, into: &streams)
        }
        await allFinished(group)
        try? await Task.sleep(nanoseconds: Self.settleNs)
        let locks = countedLocks()
        let received = host.take()
        let feedbackAfter = rig.feedback
        let feedback = FeedbackResult(
            rumbleSent: streams.rumbleFrames,
            lightbarSent: (streams.rumbleFrames + BenchRates.lightbarEvery - 1) / BenchRates.lightbarEvery,
            rumbleApplied: feedbackAfter.rumble - feedbackBefore.rumble,
            lightbarApplied: feedbackAfter.lightbar - feedbackBefore.lightbar
        )
        return RepResult(
            streams: streams.measured.map { result($0, received) },
            pacing: streams.paced.map { pacingResult($0) },
            feedback: scenario.feedback ? feedback : nil,
            refreshes: 0,
            talliedReports: 0,
            locks: locks.rows,
            nesting: locks.nesting,
            blocking: locks.blocking
        )
    }

    /// A Moonlight pad on its own input queue at `--rate`, its 16-bit sequence in the right stick's X.
    private func startPad(_ pad: Int, startNs: UInt64, durationNs: UInt64, group: DispatchGroup, into streams: inout RepStreams) {
        let pacer = makePacer(rateHz: options.rateHz, startNs: startNs, durationNs: durationNs, role: nil, timer: timer)
        let published = StampLog(capacity: pacer.frames)
        let rig = rig
        let queue = rig.inputQueues[pad]
        group.enter()
        pacer.start(
            emit: { frame in
                queue.async {
                    published.record(frame, benchNow())
                    rig.publish(pad: pad, report: GamepadReport(rx: Int16(bitPattern: UInt16(truncatingIfNeeded: frame))))
                }
            },
            finish: { queue.async { group.leave() } }
        )
        let name = pad == 0 ? "A" : "B"
        let measured = MeasuredStream(
            pad: name,
            source: ThreadRole.input.name,
            rateHz: options.rateHz,
            controllerIndex: Int(rig.padNumbers[pad]),
            published: published,
            readsSwitchStick: false
        )
        streams.add(PacedStream(name: name, schedule: pacer.schedule, issued: pacer.issued), measuring: measured)
    }

    /// The host's rumble at 100 a second, an RGB-LED event with every tenth.
    private func startHostEvents(startNs: UInt64, durationNs: UInt64, group: DispatchGroup, into streams: inout RepStreams) {
        let pacer = makePacer(rateHz: BenchRates.rumbleHz, startNs: startNs, durationNs: durationNs, role: nil, timer: timer)
        let host = host
        let number = rig.padNumbers[0]
        group.enter()
        pacer.start(
            emit: { tick in
                host.sendRumble(controller: number, low: 40000, high: 20000)
                if tick % BenchRates.lightbarEvery == 0 {
                    host.sendRgbLed(controller: number, red: 255, green: 0, blue: 128)
                }
            },
            finish: { group.leave() }
        )
        streams.rumbleFrames = pacer.frames
        streams.add(PacedStream(name: "rumble", schedule: pacer.schedule, issued: pacer.issued))
    }

    /// Every input packet naming the pad counts as one of its datagrams; its
    /// CONTROLLER_MULTI frames are the ones timed.
    private func result(_ stream: MeasuredStream, _ received: [LoopbackMoonlightHost.Received]) -> StreamResult {
        let named = received.filter { $0.inputType != nil && $0.controller.map(Int.init) == stream.controllerIndex }
        let frames = named
            .filter { $0.inputType == MoonlightInputType.controllerMulti }
            .map { StreamArrival(sequence: UInt16(bitPattern: $0.rightX), ns: $0.ns) }
        let summary = StreamLatency(sentNs: stream.published.values, arrivals: frames)
        return StreamResult(summary, pad: stream.pad, source: stream.source, rateHz: stream.rateHz, datagrams: named.count)
    }
}
