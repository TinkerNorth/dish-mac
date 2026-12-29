// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import Foundation

/// One pad's input on its way out. It is published on the one thread the
/// pad's source runs on (its GameController queue, the HID reader), which
/// owns the route, the motion gate and the touch ids; the main actor sets the
/// dead zones in an atomic word, hands the route over through a mailbox, and
/// reads what the pad last sent from the record under its seqlock. A report
/// takes no lock and builds nothing.
final class PadFeed: @unchecked Sendable {
    static let playModeActiveBit: Int64 = 1
    static let playModeDesktopBit: Int64 = 2
    static let playModeOverlayPausedBit: Int64 = 4
    static let playModeSuppressDirectHostBitMask: Int64 = playModeDesktopBit | playModeOverlayPausedBit
    static let chordSignalModeToggle: Int64 = 1
    static let chordSignalOverlayToggle: Int64 = 2
    private static let startHoldFiredSentinel: Int64 = -1

    let deviceId: String
    let record = PadRecord()
    /// The pad's dead zones, packed: written by the main actor.
    private let deadzones = AtomicWord.allocate()
    /// Play chord/desktop mode flags (bit 0 = playActive, bit 1 = desktopMode), written by `@MainActor`.
    private let playModeWord = AtomicWord.allocate(0)
    /// Atomic bitmask of pending edge signals (`chordSignalModeToggle | chordSignalOverlayToggle`).
    private let chordSignalsWord = AtomicWord.allocate(0)
    /// Monotonic `uptimeNanoseconds` when Start went down (0 = up, `-1` = hold already fired).
    private let startDownNsWord = AtomicWord.allocate(0)
    private let routeMail = Mailbox<RouteBox>()
    private let wakeMail = Mailbox<PlayChordWakeBox>()
    private let lastInputMs: AtomicInt
    private let sent: AtomicCounter

    /// Owned by the publishing thread.
    private var route: Route?
    private var wakeRelay: PlayChordWakeRelay?
    private var holdStart = HoldStartSuppressor()
    private var overlayChord = OverlayChordDetector()
    private var wasPlayActive = false
    private var wasSuppressedToHost = false
    /// The last report `publishIfChanged` let through.
    private var latch: GamepadReport?
    private var lastMotionNs: UInt64?
    private var finger0 = FingerContact()
    private var finger1 = FingerContact()

    init(deviceId: String, lastInputMs: AtomicInt, sent: AtomicCounter) {
        self.deviceId = deviceId
        self.lastInputMs = lastInputMs
        self.sent = sent
    }

    deinit {
        deadzones.deallocate()
        playModeWord.deallocate()
        chordSignalsWord.deallocate()
        startDownNsWord.deallocate()
    }

    // MARK: - The main actor's side

    func useDeadzones(_ zones: GamepadInputProcessor.Deadzones) {
        deadzones.store(zones.packed)
    }

    /// The pad's route from now on; nil sends nothing.
    func post(route: Route?) {
        routeMail.post(RouteBox(route))
    }

    /// Configures lock-free Play chord suppression, Desktop Mode, & overlay pause state.
    func setPlayChordMode(active: Bool, desktopMode: Bool, overlayPaused: Bool = false, wakeRelay: PlayChordWakeRelay?) {
        wakeMail.post(PlayChordWakeBox(wakeRelay))
        var bits: Int64 = 0
        if active {
            bits |= Self.playModeActiveBit
            if desktopMode {
                bits |= Self.playModeDesktopBit
            }
            if overlayPaused {
                bits |= Self.playModeOverlayPausedBit
            }
        }
        playModeWord.store(bits)
        if !active {
            startDownNsWord.store(0)
            _ = chordSignalsWord.exchange(0)
        }
    }

    /// Atomically drains pending chord edge signal bits (called on `DesktopVirtualMouseDriver` queue).
    func consumeChordSignals() -> Int64 {
        chordSignalsWord.exchange(0)
    }

    /// Checks whether a motionless `Hold Start 800 ms` hold has reached threshold without double-firing.
    func pollStartHoldExpiry(nowNs: UInt64) -> (fired: Bool, pending: Bool) {
        let down = startDownNsWord.load()
        guard down > 0 else { return (false, false) }
        let since = UInt64(bitPattern: down)
        guard nowNs >= since else { return (false, true) }
        if (nowNs &- since) >= HoldStartSuppressor.holdThresholdNs {
            if startDownNsWord.compareExchange(expected: down, desired: Self.startHoldFiredSentinel) {
                return (true, false)
            }
            return (false, false)
        }
        return (false, true)
    }

    // MARK: - The publishing thread's side

    /// Filter a full-state report through the dead zones, record it, stamp
    /// the moment and send it (applying zero-alloc Play chord & Desktop suppression).
    func publish(_ state: GamepadReport, nowNs: UInt64 = DispatchTime.now().uptimeNanoseconds) {
        let filtered = applyDeadzones(state, GamepadInputProcessor.Deadzones(packed: deadzones.loadRelaxed()))
        record.write(raw: state, filtered: filtered)
        lastInputMs.set(Int(uptimeMs()))
        guard let route = currentRoute() else { return }
        let modeBits = playModeWord.loadRelaxed()
        if modeBits == 0 {
            if wasPlayActive {
                holdStart.reset()
                overlayChord.reset()
                wasPlayActive = false
                wasSuppressedToHost = false
            }
            sent.increment()
            route.sink.sendReport(filtered)
            return
        }
        publishWithPlayMode(filtered, modeBits: modeBits, route: route, nowNs: nowNs)
    }

    private func publishWithPlayMode(_ filtered: GamepadReport, modeBits: Int64, route: Route, nowNs: UInt64) {
        wasPlayActive = true
        let desktopMode = (modeBits & Self.playModeDesktopBit) != 0
        let overlayPaused = (modeBits & Self.playModeOverlayPausedBit) != 0
        let relay = currentWakeRelay()
        var wakeNeeded = false

        let (overlayWire, overlayTriggered) = overlayChord.filter(report: filtered)
        if overlayTriggered {
            setChordSignalBit(Self.chordSignalOverlayToggle)
            wakeNeeded = true
        }
        if overlayTriggered || overlayWire.buttons != filtered.buttons {
            holdStart.reset()
            startDownNsWord.store(0)
        }
        if overlayPaused {
            suppressHostReportIfNeeded(route: route)
            if wakeNeeded {
                relay?.signal()
            }
            return
        }
        let startResult = filterStartHold(report: overlayWire, nowNs: nowNs, wakeNeeded: &wakeNeeded)
        if desktopMode {
            suppressHostReportIfNeeded(route: route)
            relay?.signal()
            return
        }
        wasSuppressedToHost = false
        if wakeNeeded {
            relay?.signal()
        }
        emitGameModeReport(startResult, route: route)
    }

    private func suppressHostReportIfNeeded(route: Route) {
        guard !wasSuppressedToHost else { return }
        wasSuppressedToHost = true
        sent.increment()
        route.sink.sendReport(.released)
    }

    private func emitGameModeReport(_ startResult: HoldStartFilterResult, route: Route) {
        if startResult.emitSyntheticTap {
            var tapDown = startResult.wireReport
            tapDown.buttons |= HoldStartSuppressor.startBit
            sent.increment()
            route.sink.sendReport(tapDown)
        }
        sent.increment()
        route.sink.sendReport(startResult.wireReport)
    }

    private func filterStartHold(report: GamepadReport, nowNs: UInt64, wakeNeeded: inout Bool) -> HoldStartFilterResult {
        let startDown = (report.buttons & HoldStartSuppressor.startBit) != 0
        var result = holdStart.filter(report: report, nowNs: nowNs)
        if startDown {
            let currentWord = startDownNsWord.loadRelaxed()
            if currentWord == 0 {
                let stamped = Int64(bitPattern: max(1, nowNs))
                startDownNsWord.store(stamped)
                wakeNeeded = true
            } else if currentWord == Self.startHoldFiredSentinel {
                result.modeToggled = false
            } else if result.modeToggled {
                if startDownNsWord.compareExchange(expected: currentWord, desired: Self.startHoldFiredSentinel) {
                    setChordSignalBit(Self.chordSignalModeToggle)
                    wakeNeeded = true
                } else {
                    result.modeToggled = false
                }
            }
        } else {
            let prev = startDownNsWord.exchange(0)
            if prev == Self.startHoldFiredSentinel {
                result.emitSyntheticTap = false
            }
        }
        return result
    }

    private func setChordSignalBit(_ bit: Int64) {
        var current = chordSignalsWord.loadRelaxed()
        while (current & bit) == 0 {
            if chordSignalsWord.compareExchange(expected: current, desired: current | bit) {
                return
            }
            current = chordSignalsWord.loadRelaxed()
        }
    }

    private func currentWakeRelay() -> PlayChordWakeRelay? {
        if let fresh = wakeMail.take() {
            wakeRelay = fresh.relay
        }
        return wakeRelay
    }

    /// GameController calls a pad's handler for each element that moves, so
    /// one mapped report can come again and again: only a change from the
    /// last one let through is published, as the Direct lane publishes.
    func publishIfChanged(_ state: GamepadReport) {
        guard latch != state else { return }
        latch = state
        publish(state)
    }

    /// The pad's source stopped being published: its next report goes out
    /// whole, whatever it repeats.
    func forgetLatch() {
        latch = nil
    }

    /// Forward a wire-scaled sample, thinned to the rate limit, measured
    /// from the last emitted sample so a stream of drops never pushes the
    /// deadline forward.
    func publishMotion(_ sample: MotionSample, nowNs: UInt64 = DispatchTime.now().uptimeNanoseconds) {
        guard let deltaUs = admitMotion(nowNs: nowNs) else { return }
        record.write(motion: sample)
        if (playModeWord.loadRelaxed() & Self.playModeSuppressDirectHostBitMask) != 0 {
            return
        }
        guard let route = currentRoute(), route.flags.motion else { return }
        route.sink.sendMotion(sample, timestampDeltaUs: deltaUs)
    }

    /// Forward a touchpad sample stamped with the publish instant (the
    /// framework surfaces no per-event timestamp), with the wheel's turn
    /// since the last sample, an event the POINTER frame carries.
    func publishTouchpad(_ sample: TouchpadSample, scrollV: Int16 = 0, nowNs: UInt64 = DispatchTime.now().uptimeNanoseconds) {
        record.write(touch: sample, scrollV: scrollV)
        if (playModeWord.loadRelaxed() & Self.playModeSuppressDirectHostBitMask) != 0 {
            return
        }
        guard let route = currentRoute(), route.flags.touchpad else { return }
        route.sink.sendTouchpad(sample: sample, eventTimeMs: UInt32(truncatingIfNeeded: nowNs / 1_000_000), scrollV: scrollV)
    }

    /// An unknown status byte from a future firmware reads as unknown.
    func publishBattery(level: UInt8, statusRaw: UInt8) {
        guard let route = currentRoute() else { return }
        route.sink.sendBattery(level: level, status: BatteryStatus(rawValue: statusRaw) ?? .unknown)
    }

    /// Advance both fingers' ids for one sample and return the ids to stamp
    /// on the wire: each bumps on its finger's fresh contact.
    func advanceTouchIds(finger0Active: Bool, finger1Active: Bool) -> (finger0: UInt8, finger1: UInt8) {
        finger0.advance(active: finger0Active)
        finger1.advance(active: finger1Active)
        return (finger0.id, finger1.id)
    }

    private func currentRoute() -> Route? {
        if let fresh = routeMail.take() {
            route = fresh.route
        }
        return route
    }

    /// The delta to stamp on this sample, or nil when it falls inside the
    /// rate-limit window or the clock did not advance.
    private func admitMotion(nowNs: UInt64) -> UInt32? {
        guard let previous = lastMotionNs else {
            lastMotionNs = nowNs
            return 0
        }
        guard nowNs > previous else { return nil }
        let elapsedNs = nowNs - previous
        if elapsedNs < GamepadInputProcessor.motionMinIntervalNs {
            return nil
        }
        lastMotionNs = nowNs
        return UInt32(clamping: elapsedNs / 1000)
    }
}

/// One finger's last-seen contact and its current wire id.
private struct FingerContact {
    var wasActive = false
    var id: UInt8 = 0

    mutating func advance(active: Bool) {
        id = nextTouchpadTrackingId(wasActive: wasActive, isActive: active, current: id)
        wasActive = active
    }
}

/// One route as the mailbox carries it to the publishing thread.
final class RouteBox {
    let route: Route?

    init(_ route: Route?) {
        self.route = route
    }
}

/// Carries an optional `PlayChordWakeRelay` to the publishing thread without locking.
final class PlayChordWakeBox: Sendable {
    let relay: PlayChordWakeRelay?

    init(_ relay: PlayChordWakeRelay?) {
        self.relay = relay
    }
}
