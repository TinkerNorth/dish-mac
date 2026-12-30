// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.
//
// The hot path of one Moonlight session: fresh immutable-owner per-pad lanes
// (`MoonlightPadLane`, allocated once per `acquire()` and never recycled) over
// shared `MoonlightLinkAtomics` so `ThreadRole.input` and
// `ThreadRole.moonlightUdp` run lock-free while cold `@MainActor` calls
// (`acquire`/`release`/`reannounce`/`install`/`clear`/`sendBattery`/
// `sendReleasedFromMain`) serialize on `moonlight.padLink` without ever racing
// on a live lane's single-thread state.

import DishCore
import Foundation

final class MoonlightPadLink: @unchecked Sendable {
    private let lock = TrackedLock("moonlight.padLink")
    private let atomics = MoonlightLinkAtomics()
    private let nowNs: () -> Int64
    private var lanesByNumber: [MoonlightPadLane?] = Array(repeating: nil, count: MoonlightProtocol.maxPads)
    private var table = MoonlightPadTable()
    private var sender: MoonlightPadSending?

    init(nowNs: @escaping () -> Int64 = { Int64(DispatchTime.now().uptimeNanoseconds) }) {
        self.nowNs = nowNs
    }

    // MARK: - The table

    var pads: [MoonlightPadTable.Pad] {
        lock.withLock { table.pads }
    }

    var activeMask: UInt16 {
        atomics.activeMask
    }

    var count: Int {
        lock.withLock { table.count }
    }

    var isFull: Bool {
        lock.withLock { table.isFull }
    }

    var isLive: Bool {
        lock.withLock { sender != nil }
    }

    func pad(for slotId: String) -> MoonlightPadTable.Pad? {
        lock.withLock { table.pad(for: slotId) }
    }

    /// Resolve a slot's lock-free lane (cold path on `@MainActor` when publishing routes).
    func lane(for slotId: String) -> MoonlightPadLane? {
        lock.withLock {
            guard let pad = table.pad(for: slotId) else { return nil }
            return lanesByNumber[Int(pad.number)]
        }
    }

    /// The slot behind the number a host event names; a number no session
    /// can carry names none.
    func slot(forController controller: UInt16) -> String? {
        guard controller < UInt16(MoonlightProtocol.maxPads) else { return nil }
        return lock.withLock { table.slot(for: UInt8(controller)) }
    }

    func motionWanted(_ slotId: String) -> Bool {
        guard let lane = lane(for: slotId) else { return false }
        return lane.isMotionWanted
    }

    /// Frames sent for the pad at this number since the link came up.
    func reportsSent(for number: UInt8) -> Int {
        guard Int(number) < MoonlightProtocol.maxPads else { return 0 }
        return atomics.reportsSent(for: Int(number))
    }

    /// Take the lowest free number for the slot, allocating a fresh immutable
    /// lane and announcing the pad at rest when the link is live.
    func acquire(_ slotId: String, as wanted: MoonlightAnnouncedPad) -> MoonlightPadTable.Pad? {
        let (pad, announced, mask, live) = lock.withLock { () -> (MoonlightPadTable.Pad?, Bool, UInt16, MoonlightPadSending?) in
            let held = table.pad(for: slotId)
            let pad = table.acquire(slotId, as: wanted)
            let mask = table.activeMask
            atomics.storeActiveMask(mask)
            if let pad, held == nil {
                let slotIndex = Int(pad.number)
                atomics.resetMotionRates(for: slotIndex)
                atomics.resetReportsSent(for: slotIndex)
                lanesByNumber[slotIndex] = MoonlightPadLane(
                    number: pad.number,
                    atomics: atomics,
                    initialSender: sender,
                    nowNs: nowNs
                )
            }
            return (pad, held == nil, mask, sender)
        }
        if let pad, announced, let live {
            announce(pad, mask: mask, on: live)
        }
        return pad
    }

    /// Drop the slot's pad and permanently retire its lane so any residual
    /// callbacks on the old pad's queue can never route to a later pad.
    func release(_ slotId: String) -> Int {
        let (number, remaining, mask, live) = lock.withLock { () -> (UInt8?, Int, UInt16, MoonlightPadSending?) in
            let number = table.release(slotId)
            let remaining = table.count
            let mask = table.activeMask
            atomics.storeActiveMask(mask)
            if let number {
                let slotIndex = Int(number)
                lanesByNumber[slotIndex]?.deactivate()
                lanesByNumber[slotIndex] = nil
                atomics.resetMotionRates(for: slotIndex)
            }
            return (number, remaining, mask, sender)
        }
        if let number, let live {
            live.sendControllerState(MoonlightInput.PadFrame(controller: number, activeMask: mask))
        }
        return remaining
    }

    /// The slot's pad as another pad under its number. On a live link the
    /// host unplugs the number and plugs the new pad in, then hears it at rest.
    func reannounce(_ slotId: String, as wanted: MoonlightAnnouncedPad) -> MoonlightPadTable.Pad? {
        let (pad, mask, live) = lock.withLock { () -> (MoonlightPadTable.Pad?, UInt16, MoonlightPadSending?) in
            let pad = table.reannounce(slotId, as: wanted)
            let mask = table.activeMask
            atomics.storeActiveMask(mask)
            if let pad {
                let slotIndex = Int(pad.number)
                atomics.resetMotionRates(for: slotIndex)
                lanesByNumber[slotIndex]?.resetHostState()
            }
            return (pad, mask, sender)
        }
        if let pad, let live {
            live.sendControllerReplug(number: pad.number, otherPadsMask: mask & ~(UInt16(1) << UInt16(pad.number)), arrival: pad.arrival)
            live.sendControllerState(MoonlightInput.PadFrame(controller: pad.number, activeMask: mask))
        }
        return pad
    }

    // MARK: - The session

    /// Adopt a connected session: every held pad is announced on it, at rest.
    func install(_ live: MoonlightPadSending) {
        let (pads, mask) = lock.withLock { () -> ([MoonlightPadTable.Pad], UInt16) in
            sender = live
            let pads = table.pads
            let mask = table.activeMask
            atomics.storeActiveMask(mask)
            for pad in pads {
                lanesByNumber[Int(pad.number)]?.install(sender: live)
            }
            return (pads, mask)
        }
        for pad in pads {
            announce(pad, mask: mask, on: live)
        }
    }

    /// The session is gone: the pads stay claimed, what the host asked of
    /// or was told about them is forgotten, the counts start over.
    func clear() {
        lock.withLock {
            sender = nil
            table.forgetHostState()
            for idx in 0 ..< MoonlightProtocol.maxPads {
                atomics.resetMotionRates(for: idx)
                atomics.resetReportsSent(for: idx)
                lanesByNumber[idx]?.install(sender: nil)
                lanesByNumber[idx]?.resetHostState()
            }
        }
    }

    private func announce(_ pad: MoonlightPadTable.Pad, mask: UInt16, on live: MoonlightPadSending) {
        live.sendControllerArrival(pad.arrival)
        live.sendControllerState(MoonlightInput.PadFrame(controller: pad.number, activeMask: mask))
    }

    // MARK: - Cold-path `@MainActor` & fallback entry points

    func sendReport(_ slotId: String, _ report: GamepadReport) {
        lane(for: slotId)?.sendReport(report)
    }

    func sendTouchpad(_ slotId: String, sample: TouchpadSample) {
        lane(for: slotId)?.sendTouchpad(sample: sample)
    }

    func sendMotion(_ slotId: String, _ sample: MotionSample) {
        lane(for: slotId)?.sendMotion(sample)
    }

    /// Cold-path battery delivery via `moonlight.padLink` lock + live sender
    /// without mutating a pad lane's single-thread state.
    func sendBattery(_ slotId: String, level: UInt8, status: BatteryStatus) {
        let resolved: (UInt8, MoonlightPadSending)? = lock.withLock {
            guard let pad = table.pad(for: slotId), let live = sender else { return nil }
            return (pad.number, live)
        }
        guard let (number, live) = resolved else { return }
        live.sendControllerBattery(
            controller: number,
            state: MoonlightTelemetry.batteryState(status),
            percentage: MoonlightTelemetry.batteryPercentage(Int(level))
        )
    }

    /// Cold-path released-report flush from `@MainActor` (`zeroAndSendAll`) via
    /// `moonlight.padLink` without touching the pad lane's single-thread state.
    func sendReleasedFromMain(_ slotId: String) {
        let resolved: (UInt8, UInt16, MoonlightPadSending)? = lock.withLock {
            guard let pad = table.pad(for: slotId), let live = sender else { return nil }
            return (pad.number, table.activeMask, live)
        }
        guard let (number, mask, live) = resolved else { return }
        atomics.incrementReportsSent(for: Int(number))
        live.sendControllerState(MoonlightInput.PadFrame(controller: number, activeMask: mask))
    }

    /// MOTION_EVENT from the host, on `ThreadRole.moonlightUdp` — zero locks.
    func onMotionRequest(controller: UInt16, rateHz: UInt16, type: UInt8) {
        guard controller < UInt16(MoonlightProtocol.maxPads) else { return }
        atomics.setMotionRate(controller: Int(controller), type: type, rateHz: rateHz)
    }
}
