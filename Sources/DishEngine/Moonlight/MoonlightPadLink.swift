// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.
//
// The hot path of one Moonlight session: four lock-free per-pad lanes
// (`MoonlightPadLane`, one per Moonlight controller number 0..<4) backed by a
// cold-path table lock for acquire/release/reannounce/install/clear.
// Input arrives on each pad's own thread (`ThreadRole.input`) and reads only
// its lane's lock-free mailbox/atomics; host `MOTION_EVENT` requests arrive on
// `ThreadRole.moonlightUdp` and write only atomic motion-rate words — zero
// `moonlight.padLink` lock acquisitions on either hot thread.

import DishCore
import Foundation

/// What the link sends on: the control session in production, a recorder in tests.
protocol MoonlightPadSending: AnyObject {
    func sendControllerState(_ frame: MoonlightInput.PadFrame)
    func sendControllerArrival(_ arrival: MoonlightInput.PadArrival)
    func sendControllerReplug(number: UInt8, otherPadsMask: UInt16, arrival: MoonlightInput.PadArrival)
    func sendControllerTouch(controller: UInt8, emission: MoonlightTouchEmission)
    func sendControllerMotion(controller: UInt8, type: UInt8, x: Float, y: Float, z: Float)
    func sendControllerBattery(controller: UInt8, state: UInt8, percentage: UInt8)
}

extension MoonlightControlSession: MoonlightPadSending {}

private final class MoonlightSenderBox {
    let sender: MoonlightPadSending?

    init(_ sender: MoonlightPadSending?) {
        self.sender = sender
    }
}

/// Lock-free hot-path state for one Moonlight controller number (`0..<4`).
/// Owned on the input side by the single pad thread publishing to that slot;
/// motion rates are written lock-free from `ThreadRole.moonlightUdp` and
/// session/mask/reset transitions are posted from `@MainActor`.
final class MoonlightPadLane: @unchecked Sendable {
    let number: UInt8
    private let activeMaskWord: AtomicWord
    private let nowNs: () -> Int64
    private let sentCount = AtomicInt(0)
    private let gyroRateHz = AtomicWord.allocate(0)
    private let accelRateHz = AtomicWord.allocate(0)
    private let activeFlag = AtomicBool(false)
    private let resetEpoch = AtomicInt(0)
    private let senderMail = Mailbox<MoonlightSenderBox>()

    // Owned exclusively by this pad's single publishing thread.
    private var seenResetEpoch = 0
    private var cachedSender: MoonlightPadSending?
    private var lastReport: GamepadReport?
    private var click: MoonlightPadTable.Click = .unknown
    private var differ = MoonlightTouchDiffer()
    private var lastGyroNs: Int64?
    private var lastAccelNs: Int64?

    init(number: UInt8, activeMaskWord: AtomicWord, nowNs: @escaping () -> Int64) {
        self.number = number
        self.activeMaskWord = activeMaskWord
        self.nowNs = nowNs
    }

    deinit {
        gyroRateHz.deallocate()
        accelRateHz.deallocate()
    }

    var reportsSent: Int {
        sentCount.get()
    }

    var isMotionWanted: Bool {
        gyroRateHz.load() > 0 || accelRateHz.load() > 0
    }

    func activate(sender: MoonlightPadSending?) {
        resetHostState()
        senderMail.post(MoonlightSenderBox(sender))
        activeFlag.set(true)
    }

    func deactivate() {
        activeFlag.set(false)
        senderMail.post(MoonlightSenderBox(nil))
        resetHostState()
    }

    func install(sender: MoonlightPadSending?) {
        senderMail.post(MoonlightSenderBox(sender))
    }

    func resetHostState(clearCounts: Bool = false) {
        gyroRateHz.store(0)
        accelRateHz.store(0)
        if clearCounts {
            sentCount.set(0)
        }
        _ = resetEpoch.incrementAndGet()
    }

    /// Called on `ThreadRole.moonlightUdp` with zero locks.
    func setMotionRate(type: UInt8, rateHz: UInt16) {
        switch type {
        case MoonlightMotionType.gyro:
            gyroRateHz.store(Int64(rateHz))
        case MoonlightMotionType.accelerometer:
            accelRateHz.store(Int64(rateHz))
        default:
            break
        }
    }

    // MARK: - Hot path (`ThreadRole.input`, zero locks)

    func sendReport(_ report: GamepadReport) {
        guard let live = liveSender() else { return }
        lastReport = report
        let frame = makeFrame(report: report)
        _ = sentCount.incrementAndGet()
        live.sendControllerState(frame)
    }

    func sendTouchpad(sample: TouchpadSample) {
        guard let live = liveSender() else { return }
        let nextClick: MoonlightPadTable.Click = sample.buttonPressed ? .down : .up
        let edge = click != nextClick
        click = nextClick
        if edge {
            let replay = makeFrame(report: lastReport ?? .released)
            _ = sentCount.incrementAndGet()
            live.sendControllerState(replay)
        }
        emitTouch(finger: 0, sample.finger0, on: live)
        emitTouch(finger: 1, sample.finger1, on: live)
    }

    func sendMotion(_ sample: MotionSample) {
        guard let live = liveSender() else { return }
        let now = nowNs()
        let gyroHz = gyroRateHz.load()
        if gyroHz > 0, admitMotion(rateHz: gyroHz, nowNs: now, lastSentNs: &lastGyroNs) {
            live.sendControllerMotion(
                controller: number,
                type: MoonlightMotionType.gyro,
                x: MoonlightTelemetry.gyroDegreesPerSecond(sample.gyroX),
                y: MoonlightTelemetry.gyroDegreesPerSecond(sample.gyroY),
                z: MoonlightTelemetry.gyroDegreesPerSecond(sample.gyroZ)
            )
        }
        let accelHz = accelRateHz.load()
        if accelHz > 0, admitMotion(rateHz: accelHz, nowNs: now, lastSentNs: &lastAccelNs) {
            live.sendControllerMotion(
                controller: number,
                type: MoonlightMotionType.accelerometer,
                x: MoonlightTelemetry.accelMetersPerSecondSquared(sample.accelX),
                y: MoonlightTelemetry.accelMetersPerSecondSquared(sample.accelY),
                z: MoonlightTelemetry.accelMetersPerSecondSquared(sample.accelZ)
            )
        }
    }

    func sendBattery(level: UInt8, status: BatteryStatus) {
        guard let live = liveSender() else { return }
        live.sendControllerBattery(
            controller: number,
            state: MoonlightTelemetry.batteryState(status),
            percentage: MoonlightTelemetry.batteryPercentage(Int(level))
        )
    }

    private func liveSender() -> MoonlightPadSending? {
        if let fresh = senderMail.take() {
            cachedSender = fresh.sender
        }
        let epoch = resetEpoch.get()
        if epoch != seenResetEpoch {
            seenResetEpoch = epoch
            lastReport = nil
            click = .unknown
            differ = MoonlightTouchDiffer()
            lastGyroNs = nil
            lastAccelNs = nil
        }
        guard activeFlag.get() else { return nil }
        return cachedSender
    }

    private func makeFrame(report: GamepadReport) -> MoonlightInput.PadFrame {
        MoonlightInput.PadFrame(
            controller: number,
            activeMask: UInt16(truncatingIfNeeded: activeMaskWord.loadRelaxed()),
            buttons: MoonlightPadTable.buttons(report, clickHeld: click == .down),
            leftTrigger: report.lt,
            rightTrigger: report.rt,
            leftX: report.lx,
            leftY: report.ly,
            rightX: report.rx,
            rightY: report.ry
        )
    }

    private func emitTouch(finger: Int, _ contact: TouchpadFinger, on live: MoonlightPadSending) {
        let emissions = differ.diff(
            finger: finger,
            active: contact.active,
            id: UInt32(contact.id),
            x: MoonlightTelemetry.touchNormalized(contact.x),
            y: MoonlightTelemetry.touchNormalized(contact.y)
        )
        for emission in emissions {
            live.sendControllerTouch(controller: number, emission: emission)
        }
    }

    private func admitMotion(rateHz: Int64, nowNs: Int64, lastSentNs: inout Int64?) -> Bool {
        let minIntervalNs = 1_000_000_000 / rateHz
        if let prev = lastSentNs, nowNs - prev < minIntervalNs {
            return false
        }
        lastSentNs = nowNs
        return true
    }
}

final class MoonlightPadLink: @unchecked Sendable {
    private let lock = TrackedLock("moonlight.padLink")
    private let activeMaskWord = AtomicWord.allocate(0)
    private let lanes: [MoonlightPadLane]
    private var table = MoonlightPadTable()
    private var sender: MoonlightPadSending?

    init(nowNs: @escaping () -> Int64 = { Int64(DispatchTime.now().uptimeNanoseconds) }) {
        let maskWord = activeMaskWord
        lanes = (0 ..< MoonlightProtocol.maxPads).map { index in
            MoonlightPadLane(number: UInt8(index), activeMaskWord: maskWord, nowNs: nowNs)
        }
    }

    deinit {
        activeMaskWord.deallocate()
    }

    // MARK: - The table

    var pads: [MoonlightPadTable.Pad] {
        locked { table.pads }
    }

    var activeMask: UInt16 {
        UInt16(truncatingIfNeeded: activeMaskWord.load())
    }

    var count: Int {
        locked { table.count }
    }

    var isFull: Bool {
        locked { table.isFull }
    }

    var isLive: Bool {
        locked { sender != nil }
    }

    func pad(for slotId: String) -> MoonlightPadTable.Pad? {
        locked { table.pad(for: slotId) }
    }

    /// Resolve a slot's lock-free lane (cold path on `@MainActor` when publishing routes).
    func lane(for slotId: String) -> MoonlightPadLane? {
        locked {
            guard let pad = table.pad(for: slotId) else { return nil }
            return lanes[Int(pad.number)]
        }
    }

    /// The slot behind the number a host event names; a number no session
    /// can carry names none.
    func slot(forController controller: UInt16) -> String? {
        guard controller < UInt16(MoonlightProtocol.maxPads) else { return nil }
        return locked { table.slot(for: UInt8(controller)) }
    }

    func motionWanted(_ slotId: String) -> Bool {
        guard let lane = lane(for: slotId) else { return false }
        return lane.isMotionWanted
    }

    /// Frames sent for the pad at this number since the link came up.
    func reportsSent(for number: UInt8) -> Int {
        guard Int(number) < MoonlightProtocol.maxPads else { return 0 }
        return lanes[Int(number)].reportsSent
    }

    /// Take the lowest free number for the slot, announcing the pad at rest
    /// when the link is live; the pad a slot holds already is kept and not
    /// announced again. Nil when the session carries its four.
    func acquire(_ slotId: String, as wanted: MoonlightAnnouncedPad) -> MoonlightPadTable.Pad? {
        lock.lock()
        let held = table.pad(for: slotId)
        let pad = table.acquire(slotId, as: wanted)
        let live = sender
        let mask = table.activeMask
        activeMaskWord.store(Int64(mask))
        if let pad, held == nil {
            lanes[Int(pad.number)].activate(sender: live)
        }
        lock.unlock()
        if let pad, held == nil, let live {
            announce(pad, mask: mask, on: live)
        }
        return pad
    }

    /// Drop the slot's pad. The frame that names its number with its bit
    /// cleared is the unplug (Wolf drops the pad on that frame and on no
    /// other), and the number is free once it has gone out. Returns how
    /// many pads remain.
    func release(_ slotId: String) -> Int {
        lock.lock()
        let number = table.release(slotId)
        let remaining = table.count
        let mask = table.activeMask
        activeMaskWord.store(Int64(mask))
        if let number {
            lanes[Int(number)].deactivate()
        }
        let live = sender
        lock.unlock()
        if let number, let live {
            live.sendControllerState(MoonlightInput.PadFrame(controller: number, activeMask: mask))
        }
        return remaining
    }

    /// The slot's pad as another pad under its number. On a live link the
    /// host unplugs the number and plugs the new pad in, then hears it at
    /// rest; before, only the table changes and the install announces it.
    func reannounce(_ slotId: String, as wanted: MoonlightAnnouncedPad) -> MoonlightPadTable.Pad? {
        lock.lock()
        let pad = table.reannounce(slotId, as: wanted)
        let mask = table.activeMask
        activeMaskWord.store(Int64(mask))
        if let pad {
            lanes[Int(pad.number)].resetHostState()
        }
        let live = sender
        lock.unlock()
        if let pad, let live {
            live.sendControllerReplug(number: pad.number, otherPadsMask: mask & ~(UInt16(1) << UInt16(pad.number)), arrival: pad.arrival)
            live.sendControllerState(MoonlightInput.PadFrame(controller: pad.number, activeMask: mask))
        }
        return pad
    }

    // MARK: - The session

    /// Adopt a connected session: every held pad is announced on it, at rest.
    func install(_ live: MoonlightPadSending) {
        lock.lock()
        sender = live
        let pads = table.pads
        let mask = table.activeMask
        activeMaskWord.store(Int64(mask))
        for pad in pads {
            lanes[Int(pad.number)].install(sender: live)
        }
        lock.unlock()
        for pad in pads {
            announce(pad, mask: mask, on: live)
        }
    }

    /// The session is gone: the pads stay claimed, what the host asked of
    /// or was told about them is forgotten, the counts start over.
    func clear() {
        lock.lock()
        sender = nil
        table.forgetHostState()
        for lane in lanes {
            lane.install(sender: nil)
            lane.resetHostState(clearCounts: true)
        }
        lock.unlock()
    }

    private func announce(_ pad: MoonlightPadTable.Pad, mask: UInt16, on live: MoonlightPadSending) {
        live.sendControllerArrival(pad.arrival)
        live.sendControllerState(MoonlightInput.PadFrame(controller: pad.number, activeMask: mask))
    }

    // MARK: - Direct slot entry points (fallback & unit tests)

    func sendReport(_ slotId: String, _ report: GamepadReport) {
        lane(for: slotId)?.sendReport(report)
    }

    func sendTouchpad(_ slotId: String, sample: TouchpadSample) {
        lane(for: slotId)?.sendTouchpad(sample: sample)
    }

    func sendMotion(_ slotId: String, _ sample: MotionSample) {
        lane(for: slotId)?.sendMotion(sample)
    }

    func sendBattery(_ slotId: String, level: UInt8, status: BatteryStatus) {
        lane(for: slotId)?.sendBattery(level: level, status: status)
    }

    /// MOTION_EVENT from the host, on `ThreadRole.moonlightUdp` — zero locks.
    func onMotionRequest(controller: UInt16, rateHz: UInt16, type: UInt8) {
        guard controller < UInt16(MoonlightProtocol.maxPads) else { return }
        lanes[Int(controller)].setMotionRate(type: type, rateHz: rateHz)
    }

    private func locked<T>(_ body: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body()
    }
}
