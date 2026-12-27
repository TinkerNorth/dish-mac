// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.
//
// Lock-free per-pad Moonlight hot-path lane (`MoonlightPadLane`) and its
// shared atomic tables (`MoonlightLinkAtomics`). Each pad acquisition owns a
// fresh `MoonlightPadLane` that is never recycled after `deactivate()`.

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

/// Shared lock-free atomic tables for one `MoonlightPadLink`, retained strongly
/// by the link and every `MoonlightPadLane` so no lane can outlive its words.
final class MoonlightLinkAtomics: @unchecked Sendable {
    private let activeMaskWord = AtomicWord.allocate(0)
    private let gyroRates: UnsafeMutablePointer<Int64>
    private let accelRates: UnsafeMutablePointer<Int64>
    private let sentCounts: UnsafeMutablePointer<Int64>

    init() {
        let slots = MoonlightProtocol.maxPads
        gyroRates = UnsafeMutablePointer<Int64>.allocate(capacity: slots)
        gyroRates.initialize(repeating: 0, count: slots)
        accelRates = UnsafeMutablePointer<Int64>.allocate(capacity: slots)
        accelRates.initialize(repeating: 0, count: slots)
        sentCounts = UnsafeMutablePointer<Int64>.allocate(capacity: slots)
        sentCounts.initialize(repeating: 0, count: slots)
    }

    deinit {
        let slots = MoonlightProtocol.maxPads
        activeMaskWord.deallocate()
        gyroRates.deinitialize(count: slots)
        gyroRates.deallocate()
        accelRates.deinitialize(count: slots)
        accelRates.deallocate()
        sentCounts.deinitialize(count: slots)
        sentCounts.deallocate()
    }

    var activeMask: UInt16 {
        UInt16(truncatingIfNeeded: activeMaskWord.load())
    }

    var activeMaskRelaxed: UInt16 {
        UInt16(truncatingIfNeeded: activeMaskWord.loadRelaxed())
    }

    func storeActiveMask(_ mask: UInt16) {
        activeMaskWord.store(Int64(mask))
    }

    func gyroRate(for number: UInt8) -> Int64 {
        AtomicWord(address: gyroRates.advanced(by: Int(number))).load()
    }

    func accelRate(for number: UInt8) -> Int64 {
        AtomicWord(address: accelRates.advanced(by: Int(number))).load()
    }

    func setMotionRate(controller: Int, type: UInt8, rateHz: UInt16) {
        switch type {
        case MoonlightMotionType.gyro:
            AtomicWord(address: gyroRates.advanced(by: controller)).store(Int64(rateHz))
        case MoonlightMotionType.accelerometer:
            AtomicWord(address: accelRates.advanced(by: controller)).store(Int64(rateHz))
        default:
            break
        }
    }

    func resetMotionRates(for number: Int) {
        AtomicWord(address: gyroRates.advanced(by: number)).store(0)
        AtomicWord(address: accelRates.advanced(by: number)).store(0)
    }

    func reportsSent(for number: Int) -> Int {
        Int(AtomicWord(address: sentCounts.advanced(by: number)).load())
    }

    func incrementReportsSent(for number: Int) {
        AtomicWord(address: sentCounts.advanced(by: number)).fetchAddRelaxed(1)
    }

    func resetReportsSent(for number: Int) {
        AtomicWord(address: sentCounts.advanced(by: number)).store(0)
    }
}

/// Lock-free hot-path state for ONE acquisition of a Moonlight controller slot.
/// Never recycled for a later pad: `deactivate()` permanently closes this lane
/// so any residual callbacks on the old pad's `handlerQueue` drop safely.
final class MoonlightPadLane: @unchecked Sendable {
    let number: UInt8
    private let atomics: MoonlightLinkAtomics
    private let nowNs: () -> Int64
    private let activeFlag = AtomicBool(true)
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

    init(
        number: UInt8,
        atomics: MoonlightLinkAtomics,
        initialSender: MoonlightPadSending?,
        nowNs: @escaping () -> Int64
    ) {
        self.number = number
        self.atomics = atomics
        self.nowNs = nowNs
        senderMail.post(MoonlightSenderBox(initialSender))
    }

    var isMotionWanted: Bool {
        activeFlag.get() && (atomics.gyroRate(for: number) > 0 || atomics.accelRate(for: number) > 0)
    }

    /// Permanently retires this lane on pad release. Never reactivated.
    func deactivate() {
        activeFlag.set(false)
        senderMail.post(MoonlightSenderBox(nil))
        _ = resetEpoch.incrementAndGet()
    }

    func install(sender: MoonlightPadSending?) {
        guard activeFlag.get() else { return }
        senderMail.post(MoonlightSenderBox(sender))
    }

    func resetHostState() {
        _ = resetEpoch.incrementAndGet()
    }

    // MARK: - Hot path (`ThreadRole.input` / single pad thread, zero locks)

    func sendReport(_ report: GamepadReport) {
        guard let live = liveSender() else { return }
        lastReport = report
        let frame = makeFrame(report: report)
        atomics.incrementReportsSent(for: Int(number))
        live.sendControllerState(frame)
    }

    func sendTouchpad(sample: TouchpadSample) {
        guard let live = liveSender() else { return }
        let nextClick: MoonlightPadTable.Click = sample.buttonPressed ? .down : .up
        let edge = click != nextClick
        click = nextClick
        if edge {
            let replay = makeFrame(report: lastReport ?? .released)
            atomics.incrementReportsSent(for: Int(number))
            live.sendControllerState(replay)
        }
        emitTouch(finger: 0, sample.finger0, on: live)
        emitTouch(finger: 1, sample.finger1, on: live)
    }

    func sendMotion(_ sample: MotionSample) {
        guard let live = liveSender() else { return }
        let now = nowNs()
        let gyroHz = atomics.gyroRate(for: number)
        if gyroHz > 0, admitMotion(rateHz: gyroHz, nowNs: now, lastSentNs: &lastGyroNs) {
            live.sendControllerMotion(
                controller: number,
                type: MoonlightMotionType.gyro,
                x: MoonlightTelemetry.gyroDegreesPerSecond(sample.gyroX),
                y: MoonlightTelemetry.gyroDegreesPerSecond(sample.gyroY),
                z: MoonlightTelemetry.gyroDegreesPerSecond(sample.gyroZ)
            )
        }
        let accelHz = atomics.accelRate(for: number)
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
        guard activeFlag.get() else {
            cachedSender = nil
            return nil
        }
        return cachedSender
    }

    private func makeFrame(report: GamepadReport) -> MoonlightInput.PadFrame {
        MoonlightInput.PadFrame(
            controller: number,
            activeMask: atomics.activeMaskRelaxed,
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
