// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.
//
// One Direct pad on its reader's thread. IOKit writes each input report into
// the lane's preallocated buffer and calls `hidPadReportCallback`, and the
// XUSB reader hands it each report its pipe read, on its queue; either way
// it is decoded in place: no Data, Array or String is built per report, and a
// report only reaches the processor when it changed something while the
// pad's source is Direct. A generic pad with a stored remap is read through
// the remap's fixed table, swapped whole when the store changes; while
// "Check the buttons" listens, the lane watches the declared sources for
// the next raw change and posts it once. A Steam Controller's lane also
// hears its receiver slot's controller come and go, and hands what the pad
// must be sent to its output, which writes off this thread.

import DishCore
import Foundation
import IOKit.hid
import os

/// One decoded report, whatever the decoder: the XUSB state, and the motion
/// and battery when the pad's reports carry them.
struct LaneReading: Equatable {
    let report: GamepadReport
    let motion: MotionSample?
    let battery: PadBattery?
}

/// The lane's raw counts, which the main actor reads on its own ticks.
struct LaneTallySnapshot: Equatable {
    /// Every report IOKit delivered, decoded or not.
    let reports: UInt64
    /// From the lane's opening to its first report; nil before one arrives.
    let firstReportMs: Int64?
    /// The reports in the first second after the opening.
    let reportsFirstSecond: UInt64
}

/// The lane's counters: atomic words written only on the reader's thread
/// and read on the main actor's ticks.
final class LaneTally: @unchecked Sendable {
    static let firstWindowNs: UInt64 = 1_000_000_000
    private static let nsPerMs: UInt64 = 1_000_000

    private let openedNs: UInt64
    private let reports = AtomicWord.allocate()
    /// The first report's time past the opening, plus one: zero while none.
    private let firstReportSinceOpen = AtomicWord.allocate()
    private let reportsFirstSecond = AtomicWord.allocate()

    init(openedNs: UInt64) {
        self.openedNs = openedNs
    }

    deinit {
        reports.deallocate()
        firstReportSinceOpen.deallocate()
        reportsFirstSecond.deallocate()
    }

    func count(nowNs: UInt64) {
        reports.storeRelaxed(reports.loadRelaxed() &+ 1)
        let sinceOpen = nowNs &- openedNs
        if firstReportSinceOpen.loadRelaxed() == 0 {
            firstReportSinceOpen.store(Int64(bitPattern: sinceOpen) &+ 1)
        }
        if sinceOpen < Self.firstWindowNs {
            reportsFirstSecond.storeRelaxed(reportsFirstSecond.loadRelaxed() &+ 1)
        }
    }

    func snapshot() -> LaneTallySnapshot {
        let first = firstReportSinceOpen.load()
        let firstMs = first == 0 ? nil : Int64(UInt64(bitPattern: first &- 1) / Self.nsPerMs)
        return LaneTallySnapshot(
            reports: UInt64(bitPattern: reports.loadRelaxed()),
            firstReportMs: firstMs,
            reportsFirstSecond: UInt64(bitPattern: reportsFirstSecond.loadRelaxed())
        )
    }
}

/// What a lane reaches beyond itself: the processor, and the main actor for
/// a battery change (which it sends) and a raw change "Check the buttons"
/// asked for.
struct HidPadWiring {
    let processor: GamepadInputProcessor
    /// The gate's "tell me" post, which hops to the main actor itself.
    let notify: PadGate.Notify
    /// A battery change, posted to the main actor for the slot card.
    let battery: @Sendable (_ slotId: String, _ battery: PadBattery) -> Void
    /// The raw change the walk wished for, posted to the main actor once per wish.
    var captured: @Sendable (_ slotId: String, _ capture: RawCapture) -> Void = ignoreCapture
    /// A receiver's slot gained or lost its controller, posted to the main actor.
    var linkChanged: @Sendable (_ slotId: String) -> Void = ignoreLink
    /// The Direct models the active controller data adds to the table, as
    /// the reader starts.
    var served = ServedDirectModels.none
}

/// A lane nobody asked to listen posts nowhere.
@Sendable
func ignoreCapture(_: String, _: RawCapture) {}

/// A wiring with no slot list to tell.
@Sendable
func ignoreLink(_: String) {}

final class HidPadLane: @unchecked Sendable {
    let slotId: String
    let candidate: HidPadCandidate
    let gate: PadGate
    let tally: LaneTally
    /// IOKit writes each report here; owned by the lane for its whole life.
    let buffer: UnsafeMutablePointer<UInt8>
    let capacity: Int
    /// What the pad is sent, written off this thread: a Steam Controller's.
    let output: DirectOutput?
    /// The last write's verdict, whoever wrote.
    let writes: DirectWrites
    private let wiring: HidPadWiring
    /// The last battery seen, packed, for the 30 s heartbeat on the main
    /// actor: written on the reader's thread, zero while none.
    private let batteryWord = AtomicWord.allocate()
    /// One while a controller is there: from the start for a wired pad, for
    /// a receiver's slot from its controller's first sign. Written here,
    /// read on the main actor.
    private let linkWord = AtomicWord.allocate()
    /// The slot's trackpad pick, written by the main actor and read per
    /// report; the 2015 pad's default until the pick arrives, which the
    /// 2026 pad's router reads as off.
    private let trackpadPickWord = AtomicWord.allocate(TouchpadPick.stick.code)
    /// The stored remap as a table, from the main actor to the reader.
    private let remapMail = Mailbox<RemapBox>()

    /// A fresh feed from the main actor, when the slot comes back.
    private let feedMail = Mailbox<PadFeed>()

    // Touched only on the reader's thread.

    /// The stored remap the reader took last; nil reads the model's own order.
    private var remap: HidRemapTable?
    /// Where the lane publishes: made with the lane, replaced through `feedMail`.
    private var feed: PadFeed
    /// When the pad last sent a full Switch report, for the start sequence's
    /// watch; never set on a lane that does not read Switch reports.
    private(set) var lastFullReportNs: UInt64?
    private var calibration = SwitchStickCalibration()
    private var steamHold = SteamStickHold()
    private var steamBle = SteamBleCarry()
    private var steamScroll = SteamPadScroll()
    private var tritonCarry = TritonCarry()
    private var lastSeen: GamepadReport?
    private var lastPublished: GamepadReport?
    /// The last surface published; lifted while the lane is not forwarded,
    /// so the first live surface once forwarded goes out whole.
    private var lastSurface = SteamSurface.lifted
    private var lastBattery: PadBattery?
    /// The declared sources when the walk opened, and in the last report.
    private var captureRest: HidRawState?
    private var capturePrevious = HidRawState()

    init(
        slotId: String,
        candidate: HidPadCandidate,
        wiring: HidPadWiring,
        openedNs: UInt64,
        output: DirectOutput? = nil,
        writes: DirectWrites = DirectWrites()
    ) {
        self.slotId = slotId
        self.writes = writes
        self.candidate = candidate
        self.wiring = wiring
        self.output = output
        gate = PadGate(key: slotId, notify: wiring.notify)
        tally = LaneTally(openedNs: openedNs)
        capacity = candidate.reportCapacity
        feed = wiring.processor.feed(for: slotId)
        buffer = UnsafeMutablePointer<UInt8>.allocate(capacity: capacity)
        buffer.initialize(repeating: 0, count: capacity)
        linkWord.store(candidate.receiver ? 0 : 1)
    }

    deinit {
        buffer.deallocate()
        batteryWord.deallocate()
        linkWord.deallocate()
        trackpadPickWord.deallocate()
    }

    /// The pick the router reads, as the main actor last set it.
    var trackpadPick: TouchpadPick {
        TouchpadPick(code: trackpadPickWord.load())
    }

    /// The slot's trackpad pick from now on; the next report routes by it.
    func useTrackpadPick(_ pick: TouchpadPick) {
        trackpadPickWord.store(pick.code)
    }

    /// The battery the pad last reported while Direct.
    var latestBattery: PadBattery? {
        PadBattery(packed: batteryWord.load())
    }

    /// A controller is there to read: always for a wired pad.
    var linked: Bool {
        linkWord.load() != 0
    }

    /// The slot's feed again, from the main actor, after the slot was hidden
    /// and shown: the next report publishes through it.
    func use(feed fresh: PadFeed) {
        feedMail.post(fresh)
    }

    /// The stored remap as the main actor last set it, read only there; the
    /// reader takes its own copy through `remapMail`.
    private(set) var remapTable: HidRemapTable?

    /// Swapped by the main actor; the next report reads it.
    func useRemap(_ table: HidRemapTable?) {
        remapTable = table
        remapMail.post(RemapBox(table))
    }

    /// Whether the pad streams only after the start sequence: the Switch
    /// family, whose decoder reads only full 0x30 reports.
    var startsWithSwitchSequence: Bool {
        if case .switchReport = candidate.decoder {
            true
        } else {
            false
        }
    }

    /// One report off the wire, on the reader's thread.
    func receive(_ report: UnsafeBufferPointer<UInt8>, nowNs: UInt64) {
        tally.count(nowNs: nowNs)
        switch candidate.decoder {
        case .switchReport, .hidGamepad, .xusb: receivePad(report, nowNs: nowNs)
        case .steamController, .steamControllerBle, .steamTriton: receiveSteam(report)
        }
    }

    /// A decoded Switch report is a full one, so it marks the stream whether
    /// or not the lane is forwarded.
    private func receivePad(_ report: UnsafeBufferPointer<UInt8>, nowNs: UInt64) {
        guard let reading = decode(report) else { return }
        if startsWithSwitchSequence {
            lastFullReportNs = nowNs
        }
        deliver(reading)
    }

    private func decode(_ report: UnsafeBufferPointer<UInt8>) -> LaneReading? {
        switch candidate.decoder {
        case let .switchReport(kind):
            guard let reading = decodeSwitchReport(report, kind: kind, calibration: &calibration) else { return nil }
            return LaneReading(report: reading.report, motion: reading.motion, battery: reading.battery)
        case let .hidGamepad(layout):
            return decodeGamepad(layout, report)
        case .xusb:
            return gamepadReading(decodeXusbReport(report))
        case .steamController, .steamControllerBle, .steamTriton:
            return nil
        }
    }

    // MARK: - A Steam Controller

    private func receiveSteam(_ report: UnsafeBufferPointer<UInt8>) {
        guard let reading = decodeSteam(report) else { return }
        switch reading {
        case let .state(state, motion, pads): steamState(state, motion: motion, pads: pads)
        case let .battery(battery): steamBattery(battery)
        case .link(.connected): linkUp()
        case .link(.disconnected): linkDown()
        }
    }

    /// The pads land by the slot's pick before the state is delivered, so
    /// the report the processor sees already has the pads' share of it.
    private func steamState(_ state: GamepadReport, motion: MotionSample?, pads: SteamPads) {
        let pick = TouchpadPick(code: trackpadPickWord.loadRelaxed())
        let trackpads = candidate.model?.trackpads ?? .none
        let routed = routeSteamTrackpads(pick: pick, trackpads: trackpads, pads: pads, report: state, scroll: &steamScroll)
        steamState(LaneReading(report: routed.report, motion: motion, battery: nil))
        publishSurface(routed.surface)
    }

    /// The surface goes out when it changed or the wheel turned (an event
    /// the frame carries once).
    private func publishSurface(_ surface: SteamSurface) {
        guard gate.forwards(.direct) else {
            lastSurface = .lifted
            return
        }
        let changed = lastSurface != surface
        let wheelTurned = surface.scrollV != 0
        guard changed || wheelTurned else { return }
        lastSurface = surface
        let feed = currentFeed()
        let ids = feed.advanceTouchIds(finger0Active: surface.finger0.active, finger1Active: surface.finger1.active)
        let sample = TouchpadSample(
            finger0: TouchpadFinger(active: surface.finger0.active, id: ids.finger0, x: surface.finger0.x, y: surface.finger0.y),
            finger1: TouchpadFinger(active: surface.finger1.active, id: ids.finger1, x: surface.finger1.x, y: surface.finger1.y),
            buttonPressed: surface.leftButton,
            rightButtonPressed: surface.rightButton
        )
        feed.publishTouchpad(sample, scrollV: surface.scrollV)
    }

    private func decodeSteam(_ report: UnsafeBufferPointer<UInt8>) -> SteamReading? {
        switch candidate.decoder {
        case .steamController: decodeSteamControllerPacket(report, hold: &steamHold)
        case .steamControllerBle: decodeSteamControllerBle(report, carry: &steamBle)
        case .steamTriton: decodeTritonReport(report, carry: &tritonCarry)
        case .switchReport, .hidGamepad, .xusb: nil
        }
    }

    /// A report from a receiver's slot means its controller is there, a
    /// connect event missed or not.
    private func steamState(_ reading: LaneReading) {
        if !linked {
            linkUp()
        }
        deliver(reading)
    }

    private func steamBattery(_ battery: PadBattery) {
        guard gate.forwards(.direct) else { return }
        postBatteryIfChanged(battery)
    }

    /// A controller that connects has booted, its settings gone: the output
    /// configures it again, and the slot list hears only a change.
    private func linkUp() {
        let arrived = linkWord.exchange(1) == 0
        output?.controllerConnected()
        guard arrived else { return }
        wiring.linkChanged(slotId)
    }

    /// The controller's last input must not stay held on the host.
    private func linkDown() {
        guard linkWord.exchange(0) != 0 else { return }
        output?.controllerLeft()
        releaseHeld()
        wiring.linkChanged(slotId)
    }

    /// The controller's last input, and its last touch, must not stay held
    /// on the host.
    private func releaseHeld() {
        lastSeen = nil
        steamHold = SteamStickHold()
        steamScroll = SteamPadScroll()
        guard gate.forwards(.direct) else { return }
        publishIfChanged(.released)
        publishSurface(.lifted)
    }

    /// The plain decode unless a remap is stored or the walk listens; then
    /// the declared sources once, for the table and the walk alike.
    private func decodeGamepad(_ layout: HidGamepadLayout, _ report: UnsafeBufferPointer<UInt8>) -> LaneReading? {
        let capturing = gate.capturing
        if let fresh = remapMail.take() {
            remap = fresh.table
        }
        let table = remap
        if !capturing {
            captureRest = nil
        }
        guard capturing || table != nil else { return gamepadReading(layout.decode(report)) }
        guard let raw = layout.decodeRaw(report) else { return nil }
        if capturing {
            watchCapture(raw)
        }
        guard let table else { return gamepadReading(layout.decode(report)) }
        return gamepadReading(table.apply(raw))
    }

    private func gamepadReading(_ report: GamepadReport?) -> LaneReading? {
        guard let report else { return nil }
        return LaneReading(report: report, motion: nil, battery: nil)
    }

    /// The first report after the walk opens is its rest; a change posts
    /// only while the walk wishes for one.
    private func watchCapture(_ raw: HidRawState) {
        defer { capturePrevious = raw }
        guard let rest = captureRest else {
            captureRest = raw
            return
        }
        guard let capture = rawCapture(rest: rest, previous: capturePrevious, now: raw), gate.takeCaptureWish() else { return }
        wiring.captured(slotId, capture)
    }

    /// The first report is the baseline, never a change. A lane that is not
    /// forwarded forgets what it published, so its first report once
    /// forwarded goes out whole.
    private func deliver(_ reading: LaneReading) {
        let changed = lastSeen.map { $0 != reading.report } ?? false
        lastSeen = reading.report
        let forwards = gate.pass(.direct, changed: changed)
        guard forwards else {
            lastPublished = nil
            lastBattery = nil
            return
        }
        publishIfChanged(reading.report)
        if let motion = reading.motion {
            currentFeed().publishMotion(motion)
        }
        if let battery = reading.battery {
            postBatteryIfChanged(battery)
        }
    }

    private func publishIfChanged(_ report: GamepadReport) {
        guard lastPublished != report else { return }
        lastPublished = report
        currentFeed().publish(report)
    }

    private func currentFeed() -> PadFeed {
        if let fresh = feedMail.take() {
            feed = fresh
        }
        return feed
    }

    /// The wire hears the battery from the main actor, which must read the
    /// Mac's first: a blocking call this thread never makes.
    private func postBatteryIfChanged(_ battery: PadBattery) {
        guard lastBattery != battery else { return }
        lastBattery = battery
        batteryWord.store(battery.packed)
        wiring.battery(slotId, battery)
    }
}

/// One remap as the mailbox carries it to the reader.
final class RemapBox {
    let table: HidRemapTable?

    init(_ table: HidRemapTable?) {
        self.table = table
    }
}

/// A battery reading in one word, with a presence bit so zero reads none.
extension PadBattery {
    private static let present: Int64 = 1 << 16

    init?(packed word: Int64) {
        guard word & Self.present != 0 else { return nil }
        self.init(
            level: UInt8(truncatingIfNeeded: word >> 8),
            status: BatteryStatus(rawValue: UInt8(truncatingIfNeeded: word)) ?? .unknown
        )
    }

    var packed: Int64 {
        Self.present | Int64(level) << 8 | Int64(status.rawValue)
    }
}

/// IOKit's input-report callback, on the reader's run loop: `context` is the
/// lane, retained for as long as the callback is registered.
func hidPadReportCallback(
    context: UnsafeMutableRawPointer?,
    result: IOReturn,
    sender: UnsafeMutableRawPointer?,
    type: IOHIDReportType,
    reportId: UInt32,
    report: UnsafeMutablePointer<UInt8>,
    length: CFIndex
) {
    guard let context else { return }
    autoreleasepool {
        let lane = Unmanaged<HidPadLane>.fromOpaque(context).takeUnretainedValue()
        let bytes = UnsafeBufferPointer(start: report, count: min(Int(length), lane.capacity))
        lane.receive(bytes, nowNs: DispatchTime.now().uptimeNanoseconds)
    }
}
