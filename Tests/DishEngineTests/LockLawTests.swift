// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import CryptoKit
import DishCore
import DishKernelProbes
import Foundation
import XCTest
@testable import DishEngine

/// The locks each hot thread takes, read off the production objects running
/// in their roles: a pad publishing reports, motion and touches on the input
/// queue, a Direct Switch Pro pad on the reader's thread and an XUSB pad
/// through the XUSB reader's read loop on its queue, the client's
/// receive loop opening rumble, light-bar and heartbeat-ack datagrams from a
/// loopback satellite, the heartbeat, and the main actor refreshing the
/// routing table every 100 ms; and on a run of its own, a pad bound to a
/// Moonlight host on the loopback, whose control socket's queue opens the
/// host's rumble and RGB-LED events. The lists are a ratchet: a lock that
/// appears fails, and so does a listed one no longer observed until it is
/// deleted. Both the satellite and Moonlight hot-thread lists are empty:
/// their hot threads take zero locks.
@MainActor
final class LockLawTests: XCTestCase {

    #if LOCK_STATS
    func testEachHotThreadTakesExactlyTheLocksOnItsList() throws {
        let run = try runTheHotPaths()
        XCTAssertGreaterThan(run.inputArrivals, 0, "the pad's reports reached the satellite")
        XCTAssertGreaterThan(run.directArrivals, 0, "the Direct pad's reports reached the satellite")
        XCTAssertGreaterThan(run.steamArrivals, 0, "the Steam Controller's reports reached the satellite")
        XCTAssertGreaterThan(run.steamTouches, 0, "and its trackpads as touch frames")
        XCTAssertGreaterThan(run.xusbArrivals, 0, "the XUSB pad's reports reached the satellite")
        XCTAssertGreaterThan(run.feedback.rumble, 0, "rumble reached the actuators")
        XCTAssertGreaterThan(run.feedback.lightbar, 0, "the light bar reached the actuators")
        XCTAssertGreaterThan(run.feedback.speakerAudio, 0, "speaker audio reached the lock-free pad audio table")
        XCTAssertGreaterThan(run.feedback.hapticAudio, 0, "haptic audio reached the lock-free pad audio table")
        XCTAssertGreaterThan(run.tallied, 0, "the main actor read the tally")
        let snapshot = run.snapshot
        expectExactly("Input may acquire", observed: snapshot.acquired(by: .input), listed: LockLaws.inputMayAcquire)
        expectExactly("HidReader may acquire", observed: snapshot.acquired(by: .hidReader), listed: LockLaws.hidReaderMayAcquire)
        expectExactly("Send may acquire", observed: snapshot.acquired(by: .send), listed: LockLaws.sendMayAcquire)
        expectExactly("Receive may acquire", observed: snapshot.acquired(by: .receive), listed: LockLaws.receiveMayAcquire)
        expectExactly("Feedback may acquire", observed: snapshot.acquired(by: .feedback), listed: LockLaws.feedbackMayAcquire)
        expectExactly("held across a blocking call", observed: labels(snapshot.blocking.keys), listed: LockLaws.blockingMayHold)
        expectExactly("taken inside another", observed: labels(snapshot.edges.keys), listed: LockLaws.orderMayNest)
        XCTAssertNil(nestingCycle(Array(snapshot.edges.keys)), "the nesting order has a cycle")
    }

    func testEachMoonlightThreadTakesExactlyTheLocksOnItsList() async throws {
        let run = try await runTheMoonlightPath()
        XCTAssertGreaterThan(run.frames, 0, "the pad's frames reached the host")
        XCTAssertGreaterThan(run.feedback.rumble, 0, "the host's rumble reached the actuators")
        XCTAssertGreaterThan(run.feedback.lightbar, 0, "the host's light reached the actuators")
        let snapshot = run.snapshot
        expectExactly(
            "Input may acquire on the Moonlight path",
            observed: snapshot.acquired(by: .input),
            listed: MoonlightLockLaws.inputMayAcquire
        )
        expectExactly(
            "Send may acquire on the Moonlight path",
            observed: snapshot.acquired(by: .send),
            listed: MoonlightLockLaws.sendMayAcquire
        )
        expectExactly(
            "Heartbeat may acquire on the Moonlight path",
            observed: snapshot.acquired(by: .heartbeat),
            listed: MoonlightLockLaws.heartbeatMayAcquire
        )
        expectExactly(
            "MoonlightUdp may acquire",
            observed: snapshot.acquired(by: .moonlightUdp),
            listed: MoonlightLockLaws.moonlightUdpMayAcquire
        )
        expectExactly(
            "Feedback may acquire on the Moonlight path",
            observed: snapshot.acquired(by: .feedback),
            listed: MoonlightLockLaws.feedbackMayAcquire
        )
        expectExactly(
            "held across a blocking call on the Moonlight path",
            observed: labels(snapshot.blocking.keys),
            listed: MoonlightLockLaws.blockingMayHold
        )
        expectExactly(
            "taken inside another on the Moonlight path",
            observed: labels(snapshot.edges.keys),
            listed: MoonlightLockLaws.orderMayNest
        )
        XCTAssertNil(nestingCycle(Array(snapshot.edges.keys)), "the nesting order has a cycle")
    }

    func testSatelliteLifecycleRekeyAndCloseHoldZeroLocksAcrossBlockingCalls() throws {
        let satellite = try LoopbackSatellite(capacity: 1024)
        satellite.start()
        defer { _ = satellite.stop() }
        let client = SatelliteClient()
        let keyA = SymmetricKey(data: Data(repeating: 0x11, count: 32))
        let keyB = SymmetricKey(data: Data(repeating: 0x22, count: 32))

        resetLockStats()
        XCTAssertTrue(client.setConnectionParams(host: "127.0.0.1", udpPort: satellite.port, token: satellite.token, sessionKey: keyA))
        client.sendReport(controllerIndex: 0, report: GamepadReport(buttons: 1))
        XCTAssertTrue(client.setConnectionParams(host: "127.0.0.1", udpPort: satellite.port, token: satellite.token, sessionKey: keyB))
        client.sendReport(controllerIndex: 0, report: GamepadReport(buttons: 2))
        client.flushSends()
        client.closeSocket()

        let snapshot = lockStatsSnapshot()
        XCTAssertEqual(snapshot.acquired(by: .send), [], "Send thread must acquire zero tracked locks")
        XCTAssertEqual(labels(snapshot.blocking.keys), [], "re-key and closeSocket must never hold a TrackedLock across blocking calls")
        XCTAssertEqual(labels(snapshot.edges.keys), [], "re-key and closeSocket must not nest tracked locks")
    }

    func testProductionFeedbackQueueAndPadActuatorsTakeZeroTrackedLocks() {
        let input = controllerInput()
        let pad = input.feedback.pad(for: "law-slot")
        resetLockStats()
        input.padActuators.file(nil, for: "law-slot")
        pad.post(rumble: RumbleCommand(controllerIndex: 0, strongMagnitude: 10000, weakMagnitude: 5000, durationMs: 50))
        pad.post(lightbar: LightbarCommand(controllerIndex: 0, r: 10, g: 20, b: 30))
        input.padActuators.queue.sync {}

        let snapshot = lockStatsSnapshot()
        XCTAssertEqual(snapshot.acquired(by: .feedback), [], "production dish.feedback queue must acquire zero tracked locks")
    }

    private struct MoonlightRun {
        let snapshot: LockStatsSnapshot
        let frames: Int
        let feedback: FramePathFeedback
    }

    /// The pad publishes on its queue and the host sends its events from a
    /// thread of its own for as long as the satellite run takes, while the
    /// main actor refreshes the routing; the session's clock ticks on its
    /// own queue.
    private func runTheMoonlightPath() async throws -> MoonlightRun {
        let host = try LoopbackMoonlightHost(capacity: 100_000)
        host.start()
        defer { host.stop() }
        let rig = try await MoonlightPathRig.connect(to: host, pads: 1)
        resetLockStats()
        let group = DispatchGroup()
        let finished = AtomicBool(false)
        startMoonlightProducer(rig, group: group)
        startHostEvents(host, controller: rig.padNumbers[0], group: group)
        group.notify(queue: .main) { finished.set(true) }
        var tick = 0
        let giveUp = Date().addingTimeInterval(LockLawRun.limitSeconds)
        while tick < LockLawRun.mainTicks || !finished.get(), Date() < giveUp {
            rig.refreshRouting()
            try await Task.sleep(nanoseconds: LockLawRun.mainTickNs)
            tick += 1
        }
        XCTAssertTrue(finished.get(), "the producers finished")
        try await Task.sleep(nanoseconds: LockLawRun.settleNs)
        let snapshot = lockStatsSnapshot()
        let feedback = rig.feedback
        rig.close()
        let number = rig.padNumbers[0]
        let frames = host.take().filter { $0.inputType == MoonlightInputType.controllerMulti && $0.controller == number }
        return MoonlightRun(snapshot: snapshot, frames: frames.count, feedback: feedback)
    }

    private func startMoonlightProducer(_ rig: MoonlightPathRig, group: DispatchGroup) {
        let queue = rig.inputQueues[0]
        group.enter()
        startThread {
            for frame in 0 ..< LockLawRun.frames {
                queue.async { publishMoonlightFrame(frame, on: rig) }
                Thread.sleep(forTimeInterval: LockLawRun.frameSeconds)
            }
            queue.async { group.leave() }
        }
    }

    private func startHostEvents(_ host: LoopbackMoonlightHost, controller: UInt16, group: DispatchGroup) {
        group.enter()
        startThread {
            for tick in 0 ..< LockLawRun.rumbleTicks {
                host.sendRumble(controller: controller, low: 30000, high: 10000)
                if tick % LockLawRun.lightbarEvery == 0 {
                    host.sendRgbLed(controller: controller, red: 0, green: 64, blue: 255)
                }
                Thread.sleep(forTimeInterval: LockLawRun.rumbleSeconds)
            }
            group.leave()
        }
    }

    private struct HotRun {
        let snapshot: LockStatsSnapshot
        let inputArrivals: Int
        let directArrivals: Int
        let steamArrivals: Int
        let steamTouches: Int
        let xusbArrivals: Int
        let feedback: FramePathFeedback
        let tallied: UInt64
    }

    private func runTheHotPaths() throws -> HotRun {
        let satellite = try LoopbackSatellite(capacity: 100_000)
        satellite.start()
        let rig = try FramePathRig(satellitePort: satellite.port, token: satellite.token, key: satellite.key, pads: 1)
        let direct = try rig.addSwitchProLane()
        let steam = try rig.addSteamControllerLane()
        let xusb = try XusbLawPad(rig: rig)
        drainMain()
        resetLockStats()
        let group = DispatchGroup()
        startInputProducer(rig, group: group)
        startDirectReader(direct, group: group)
        startSteamReader(steam, group: group)
        startXusbReader(xusb, group: group)
        startFeedbackSender(satellite, controllerIndex: UInt8(rig.controllerIndices[0]), group: group)
        var tallied: UInt64 = 0
        var tick = 0
        let giveUp = Date().addingTimeInterval(LockLawRun.limitSeconds)
        while tick < LockLawRun.mainTicks || group.wait(timeout: .now()) == .timedOut, Date() < giveUp {
            rig.refreshRouting()
            if tick % LockLawRun.tallyEvery == 0 {
                tallied = rig.reportsCounted()
            }
            RunLoop.main.run(until: Date().addingTimeInterval(LockLawRun.mainTickSeconds))
            tick += 1
        }
        XCTAssertEqual(group.wait(timeout: .now()), .success, "the producers finished")
        RunLoop.main.run(until: Date().addingTimeInterval(LockLawRun.settleSeconds))
        let snapshot = lockStatsSnapshot()
        let feedback = rig.feedback
        rig.close()
        let arrivals = satellite.stop()
        return HotRun(
            snapshot: snapshot,
            inputArrivals: inputs(arrivals, controllerIndex: rig.controllerIndices[0]),
            directArrivals: inputs(arrivals, controllerIndex: direct.controllerIndex),
            steamArrivals: inputs(arrivals, controllerIndex: steam.controllerIndex),
            steamTouches: touches(arrivals, controllerIndex: steam.controllerIndex),
            xusbArrivals: inputs(arrivals, controllerIndex: xusb.controllerIndex),
            feedback: feedback,
            tallied: tallied
        )
    }

    private func startInputProducer(_ rig: FramePathRig, group: DispatchGroup) {
        let queue = rig.inputQueues[0]
        group.enter()
        startThread {
            for frame in 0 ..< LockLawRun.frames {
                queue.async { publishFrame(frame, on: rig) }
                Thread.sleep(forTimeInterval: LockLawRun.frameSeconds)
            }
            queue.async { group.leave() }
        }
    }

    private func startDirectReader(_ direct: DirectFeed, group: DispatchGroup) {
        group.enter()
        startThread {
            ThreadRole.hidReader.enterThread()
            for frame in 0 ..< LockLawRun.frames {
                direct.feed(rightStickX: LockLawRun.stickBase + UInt16(frame % 256), rightStickY: LockLawRun.stickBase)
                Thread.sleep(forTimeInterval: LockLawRun.frameSeconds)
            }
            group.leave()
        }
    }

    /// A finger sliding along the 2015 pad's right trackpad, which the pad
    /// pick lands on the touch surface.
    private func startSteamReader(_ steam: SteamPadFeed, group: DispatchGroup) {
        group.enter()
        startThread {
            ThreadRole.hidReader.enterThread()
            for frame in 0 ..< LockLawRun.frames {
                steam.feed(rightPadX: Int16(truncatingIfNeeded: frame * LockLawRun.padStep), rightPadY: Int16(LockLawRun.padStep))
                Thread.sleep(forTimeInterval: LockLawRun.frameSeconds)
            }
            group.leave()
        }
    }

    /// The right stick sweeping, a report per frame, completed on the XUSB
    /// reader's queue as IOUSBHost completes each read.
    private func startXusbReader(_ xusb: XusbLawPad, group: DispatchGroup) {
        group.enter()
        startThread {
            for frame in 0 ..< LockLawRun.frames {
                xusb.pipe.post(XusbFixtures.report(rightStickX: Int16(truncatingIfNeeded: frame * LockLawRun.padStep)))
                Thread.sleep(forTimeInterval: LockLawRun.frameSeconds)
            }
            group.leave()
        }
    }

    private func startFeedbackSender(_ satellite: LoopbackSatellite, controllerIndex: UInt8, group: DispatchGroup) {
        let opusPayload = Data([0xF8, 0xFF, 0xFE, 0x01, 0x02, 0x03])
        group.enter()
        startThread {
            for tick in 0 ..< LockLawRun.rumbleTicks {
                satellite.sendRumble(controllerIndex: controllerIndex, strong: 30000, weak: 10000, durationMs: 100)
                if tick % LockLawRun.lightbarEvery == 0 {
                    satellite.sendLightbar(controllerIndex: controllerIndex, red: 0, green: 64, blue: 255)
                }
                if tick % 2 == 0 {
                    let seq = UInt16(truncatingIfNeeded: tick / 2)
                    satellite.sendSpeakerAudio(controllerIndex: controllerIndex, seq: seq, opus: opusPayload)
                    satellite.sendHapticAudio(controllerIndex: controllerIndex, seq: seq, opus: opusPayload)
                }
                Thread.sleep(forTimeInterval: LockLawRun.rumbleSeconds)
            }
            group.leave()
        }
    }

    private func expectExactly(_ law: String, observed: Set<String>, listed: [String: Allowance]) {
        let unlisted = observed.subtracting(listed.keys).sorted()
        let stale = Set(listed.keys).subtracting(observed).sorted()
        for name in unlisted {
            XCTFail("\(law): \(name) is not on the list")
        }
        for name in stale {
            XCTFail("\(law): \(name) (\(listed[name]?.rawValue ?? "")) is listed but no longer observed; delete it")
        }
        if !unlisted.isEmpty || !stale.isEmpty {
            print("\(law), observed: \(observed.sorted())")
        }
    }
    #else
    func testTheLawsNeedTheLockStatsBuild() throws {
        throw XCTSkip("built without LOCK_STATS; run swift test -Xswiftc -DLOCK_STATS")
    }
    #endif
}

#if LOCK_STATS
/// Why a lock may be taken on a hot thread: by design, or as debt the hot
/// path still owes.
private enum Allowance: String {
    case byDesign = "by design"
    case debt
}

/// Today's locks per hot thread, exactly. Pairs read `first > second`: an
/// outer lock and one taken inside it, or a blocking call and a lock held
/// across it.
private enum LockLaws {
    static let inputMayAcquire: [String: Allowance] = [:]

    static let hidReaderMayAcquire: [String: Allowance] = [:]

    static let sendMayAcquire: [String: Allowance] = [:]

    static let receiveMayAcquire: [String: Allowance] = [:]

    static let feedbackMayAcquire: [String: Allowance] = [:]

    static let blockingMayHold: [String: Allowance] = [:]

    static let orderMayNest: [String: Allowance] = [:]
}

/// Today's locks on the Moonlight path, exactly, from its own run.
/// ZERO locks on ALL Moonlight hot threads: direct ENet input send runs via
/// `TurnQueue` + `MoonlightOutboundRing` over raw BSD UDP sockets.
private enum MoonlightLockLaws {
    static let inputMayAcquire: [String: Allowance] = [:]
    static let sendMayAcquire: [String: Allowance] = [:]
    static let heartbeatMayAcquire: [String: Allowance] = [:]
    static let moonlightUdpMayAcquire: [String: Allowance] = [:]
    static let feedbackMayAcquire: [String: Allowance] = [:]
    static let blockingMayHold: [String: Allowance] = [:]
    static let orderMayNest: [String: Allowance] = [:]
}

/// An XUSB pad bound in the rig and read through the reader's read loop, on
/// a queue the XUSB reader would make.
private final class XusbLawPad: @unchecked Sendable {
    let pipe: FakeUsbInputPipe
    let controllerIndex: Int
    private let reads: XusbReadLoop

    @MainActor
    init(rig: FramePathRig) throws {
        let attached = try rig.addDirectLane(XCTUnwrap(xusbPadCandidate(XusbFixtures.ultimate2())))
        let queue = ThreadRole.hidReader.queue(label: XusbPadReader.queueLabel, qos: .userInteractive)
        pipe = FakeUsbInputPipe(queue: queue)
        controllerIndex = attached.index
        reads = XusbReadLoop(lane: attached.lane, pipe: pipe, failed: ignoreReadFailure)
        let first = queue.sync { reads.start() }
        XCTAssertEqual(first, kIOReturnSuccess)
    }
}

private func ignoreReadFailure(_: String, _: IOReturn) {}

/// The run's shape: at least two and a half seconds, so the heartbeat's
/// second beat and its ack land inside it, and as long as the producers'
/// sleeps take on a coarse runner timer.
private enum LockLawRun {
    static let limitSeconds: TimeInterval = 60
    static let frames = 2000
    static let frameSeconds = 0.001
    static let mainTicks = 25
    static let mainTickSeconds = 0.1
    static let mainTickNs: UInt64 = 100_000_000
    static let tallyEvery = 10
    static let rumbleTicks = 220
    static let rumbleSeconds = 0.01
    static let lightbarEvery = 10
    static let settleSeconds = 0.3
    static let settleNs: UInt64 = 300_000_000
    /// A raw Switch stick value just past the dead zone.
    static let stickBase: UInt16 = 2369
    /// The Steam pad's finger moves this far per frame, so every surface differs.
    static let padStep = 16
}

/// A producer at the input queue's quality of service, as a pad's are.
private func startThread(_ body: @escaping @Sendable () -> Void) {
    let thread = Thread(block: body)
    thread.qualityOfService = .userInteractive
    thread.start()
}

/// One input-queue event as GameController delivers them: a report, and on
/// every fourth a motion sample, on every eighth a touch.
private func publishFrame(_ frame: Int, on rig: FramePathRig) {
    rig.publish(pad: 0, report: GamepadReport(rx: Int16(truncatingIfNeeded: frame)))
    if frame % 4 == 0 {
        rig.publishMotion(pad: 0, sample: MotionSample(gyroX: 10, gyroY: 0, gyroZ: 0, accelX: 0, accelY: 0, accelZ: 8192))
    }
    if frame % 8 == 0 {
        rig.publishTouchpad(pad: 0, x: 1000, y: -1000)
    }
}

/// The same events on a pad bound to a Moonlight host.
private func publishMoonlightFrame(_ frame: Int, on rig: MoonlightPathRig) {
    rig.publish(pad: 0, report: GamepadReport(rx: Int16(truncatingIfNeeded: frame)))
    if frame % 4 == 0 {
        rig.publishMotion(pad: 0, sample: MotionSample(gyroX: 10, gyroY: 0, gyroZ: 0, accelX: 0, accelY: 0, accelZ: 8192))
    }
    if frame % 8 == 0 {
        rig.publishTouchpad(pad: 0, x: 1000, y: -1000)
    }
}

private func inputs(_ arrivals: [LoopbackSatellite.Arrival], controllerIndex: Int) -> Int {
    arrivals.filter { $0.msgType == ProtocolConstants.msgInput && Int($0.controllerIndex) == controllerIndex }.count
}

private func touches(_ arrivals: [LoopbackSatellite.Arrival], controllerIndex: Int) -> Int {
    arrivals.filter { $0.msgType == ProtocolConstants.msgTouchpad && Int($0.controllerIndex) == controllerIndex }.count
}

private func labels(_ pairs: some Sequence<LockPair>) -> Set<String> {
    Set(pairs.map { "\($0.first) > \($0.second)" })
}

/// A cycle in the nesting order as the locks along it, or nil.
private func nestingCycle(_ edges: [LockPair]) -> [String]? {
    var next: [String: [String]] = [:]
    for edge in edges {
        next[edge.first, default: []].append(edge.second)
    }
    var visiting: Set<String> = []
    var done: Set<String> = []
    var path: [String] = []
    func visit(_ node: String) -> [String]? {
        visiting.insert(node)
        path.append(node)
        for target in next[node] ?? [] {
            if visiting.contains(target) {
                return Array(path.drop { $0 != target }) + [target]
            }
            if !done.contains(target), let found = visit(target) {
                return found
            }
        }
        path.removeLast()
        visiting.remove(node)
        done.insert(node)
        return nil
    }
    for node in next.keys.sorted() where !done.contains(node) {
        if let found = visit(node) {
            return found
        }
    }
    return nil
}
#endif
