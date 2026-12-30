// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.
//
// Off-MainActor, 0 Hz-idle Desktop Mode virtual mouse & gamepad chord edge
// driver (D-99, D-108). Zero `@unchecked Sendable` (uses `TrackedLock` +
// `DispatchSourceUserDataOr` + `DispatchSourceTimer`).

import DishCore
import Foundation

/// Lock-free wake bridge handed to `PadFeed` via `Mailbox` so the publishing
/// thread signals `DesktopVirtualMouseDriver` with 0 locks and 0 allocations.
final class PlayChordWakeRelay: Sendable {
    private let wakeSource: any DispatchSourceUserDataOr

    init(wakeSource: any DispatchSourceUserDataOr) {
        self.wakeSource = wakeSource
    }

    func signal() {
        wakeSource.or(data: 1)
    }
}

/// Drives full D-99 Desktop Mode controller virtual mouse (R-stick move, L-stick
/// 2D scroll, A/R2 left click, B/L2 right click, X middle click, LB/RB back/fwd,
/// D-Pad arrows, Y virtual keyboard) and edge-only `@MainActor` notifications
/// (`Hold Start 800 ms` mode toggle, `LB+RB+Select+Start` overlay chord) on a
/// dedicated background queue that rests at 0 Hz whenever idle.
final class DesktopVirtualMouseDriver: Sendable {
    private static let tickIntervalNs: UInt64 = 8_333_333 // 120 Hz only while actively deflecting
    private static let idleTicksBeforeSuspend = 3

    struct Callbacks: Sendable {
        var onModeToggle: @Sendable () -> Void = {}
        var onOverlayToggle: @Sendable () -> Void = {}
        var onVirtualKeyboardToggle: @Sendable () -> Void = {}
    }

    private struct Config: Sendable {
        var active = false
        var desktopMode = false
        var sink: (any PlayInputSink)?
        var feeds: [PadFeed] = []
        var callbacks = Callbacks()
    }

    private struct RuntimeState: Sendable {
        var mapper = DesktopVirtualMouseMapper()
        var lastButtons: PointerButtonMask = []
        var lastDpadMask: UInt8 = 0
        var keySeq: UInt16 = 0
        var idleTicks = 0
        var timerRunning = false
        var stopped = false
        var timer: (any DispatchSourceTimer)?
        var wakeSource: (any DispatchSourceUserDataOr)?
    }

    private let queue = DispatchQueue(
        label: "com.tinkernorth.dish.virtualMouse",
        qos: .userInteractive,
        autoreleaseFrequency: .workItem
    )
    private let config = TrackedLock(Config(), "play.virtualMouseConfig")
    private let runtime = TrackedLock(RuntimeState(), "play.virtualMouseRuntime")
    let wakeRelay: PlayChordWakeRelay

    init(callbacks: Callbacks = Callbacks()) {
        let wake = DispatchSource.makeUserDataOrSource(queue: queue)
        wakeRelay = PlayChordWakeRelay(wakeSource: wake)
        config.withLock { $0.callbacks = callbacks }
        runtime.withLock { $0.wakeSource = wake }
        wake.setEventHandler { [weak self] in
            self?.handleWakeOnQueue()
        }
        wake.resume()
    }

    deinit {
        stop()
    }

    /// Cold-path configuration called from `@MainActor` when Play opens, closes,
    /// switches mode, or changes bound pads.
    func configure(active: Bool, desktopMode: Bool, sink: (any PlayInputSink)?, feeds: [PadFeed]) {
        config.withLock { cfg in
            cfg.active = active
            cfg.desktopMode = desktopMode
            cfg.sink = sink
            cfg.feeds = feeds
        }
        queue.async { [weak self] in
            self?.reconcileConfigurationOnQueue()
        }
    }

    func setCallbacks(_ callbacks: Callbacks) {
        config.withLock { $0.callbacks = callbacks }
    }

    func stop() {
        let (timer, wake) = runtime.withLock { state -> ((any DispatchSourceTimer)?, (any DispatchSourceUserDataOr)?) in
            guard !state.stopped else { return (nil, nil) }
            state.stopped = true
            let existingTimer = state.timer
            let existingWake = state.wakeSource
            state.timer = nil
            state.wakeSource = nil
            state.timerRunning = false
            return (existingTimer, existingWake)
        }
        if let timer {
            timer.cancel()
        }
        wake?.cancel()
    }

    /// Exposed for deterministic unit tests verifying timer idling and dispatch.
    var isTimerRunning: Bool {
        runtime.withLock { $0.timerRunning }
    }

    private func reconcileConfigurationOnQueue() {
        let cfg = config.withLock { $0 }
        if !cfg.active || !cfg.desktopMode {
            releaseHeldDesktopInputs(sink: cfg.sink)
            if !cfg.active {
                suspendTimerIfRunning()
            }
        }
        handleWakeOnQueue()
    }

    private func handleWakeOnQueue() {
        let cfg = config.withLock { $0 }
        guard cfg.active else {
            suspendTimerIfRunning()
            return
        }
        let nowNs = DispatchTime.now().uptimeNanoseconds
        let hasActiveHold = drainChordSignalsAndHolds(cfg: cfg, nowNs: nowNs)
        var shouldTick = hasActiveHold
        if cfg.desktopMode {
            let movedOrPressed = stepDesktopMouse(cfg: cfg)
            if movedOrPressed {
                shouldTick = true
            }
        }
        if shouldTick {
            runtime.withLock { $0.idleTicks = 0 }
            ensureTimerRunning()
        }
    }

    private func handleTimerTickOnQueue() {
        let cfg = config.withLock { $0 }
        guard cfg.active else {
            suspendTimerIfRunning()
            return
        }
        let nowNs = DispatchTime.now().uptimeNanoseconds
        let hasActiveHold = drainChordSignalsAndHolds(cfg: cfg, nowNs: nowNs)
        var activeMotion = hasActiveHold
        if cfg.desktopMode, stepDesktopMouse(cfg: cfg) {
            activeMotion = true
        }
        if activeMotion {
            runtime.withLock { $0.idleTicks = 0 }
            return
        }
        let shouldSuspend = runtime.withLock { state -> Bool in
            state.idleTicks += 1
            return state.idleTicks >= Self.idleTicksBeforeSuspend
        }
        if shouldSuspend {
            suspendTimerIfRunning()
        }
    }

    private func drainChordSignalsAndHolds(cfg: Config, nowNs: UInt64) -> Bool {
        var modeToggled = false
        var overlayToggled = false
        var anyHoldPending = false
        for feed in cfg.feeds {
            let bits = feed.consumeChordSignals()
            if (bits & PadFeed.chordSignalModeToggle) != 0 {
                modeToggled = true
            }
            if (bits & PadFeed.chordSignalOverlayToggle) != 0 {
                overlayToggled = true
            }
            let holdOutcome = feed.pollStartHoldExpiry(nowNs: nowNs)
            if holdOutcome.fired {
                modeToggled = true
            } else if holdOutcome.pending {
                anyHoldPending = true
            }
        }
        if modeToggled {
            cfg.callbacks.onModeToggle()
        }
        if overlayToggled {
            cfg.callbacks.onOverlayToggle()
        }
        return anyHoldPending
    }

    private func stepDesktopMouse(cfg: Config) -> Bool {
        guard let sink = cfg.sink else { return false }
        var combined = GamepadReport.released
        var found = false
        for feed in cfg.feeds {
            guard let report = feed.record.read()?.filtered else { continue }
            found = true
            if report != .released {
                combined = report
                break
            }
        }
        guard found else { return false }
        let (frame, buttonDiffs, dpadDiffs) = runtime.withLock { state -> (
            DesktopVirtualMouseFrame,
            [(UInt8, Bool)],
            [(UInt16, Bool)]
        ) in
            let frame = state.mapper.map(report: combined)
            let bDiffs = Self.diffButtons(from: state.lastButtons, to: frame.buttons)
            let dDiffs = Self.diffDpad(from: state.lastDpadMask, to: frame.dpadMask)
            state.lastButtons = frame.buttons
            state.lastDpadMask = frame.dpadMask
            return (frame, bDiffs, dDiffs)
        }
        emitDesktopFrame(frame, buttonDiffs: buttonDiffs, dpadDiffs: dpadDiffs, sink: sink, callbacks: cfg.callbacks)
        return frame.hasMotion || !buttonDiffs.isEmpty || !dpadDiffs.isEmpty
    }
}

private extension DesktopVirtualMouseDriver {
    func emitDesktopFrame(
        _ frame: DesktopVirtualMouseFrame,
        buttonDiffs: [(UInt8, Bool)],
        dpadDiffs: [(UInt16, Bool)],
        sink: any PlayInputSink,
        callbacks: Callbacks
    ) {
        let nowUs = UInt32(truncatingIfNeeded: MediaUdpSocket.monotonicNowUs())
        if frame.dx != 0 || frame.dy != 0 {
            sink.sendPointerRel(PointerRelPacket(
                dx: frame.dx,
                dy: frame.dy,
                buttons: frame.buttons,
                flags: 0x03,
                wheelV: 0,
                wheelH: 0,
                eventTimeUs: nowUs
            ))
        }
        if frame.scrollV != 0 || frame.scrollH != 0 {
            sink.sendScroll(vertical: frame.scrollV, horizontal: frame.scrollH, activeButtons: frame.buttons)
        }
        for (button, down) in buttonDiffs {
            sink.sendMouseButton(down: down, button: button, activeButtons: frame.buttons)
        }
        for (usage, down) in dpadDiffs {
            let seq = runtime.withLock { state -> UInt16 in
                state.keySeq &+= 1
                return state.keySeq
            }
            sink.sendKeyboard(KeyboardPacket(
                hidUsage: usage,
                flags: down ? .keyDown : [],
                modifiers: [],
                seq: seq,
                eventTimeUs: nowUs
            ))
        }
        if frame.toggleVirtualKeyboard {
            callbacks.onVirtualKeyboardToggle()
        }
    }

    func releaseHeldDesktopInputs(sink: (any PlayInputSink)?) {
        let (buttons, dpad) = runtime.withLock { state -> (PointerButtonMask, UInt8) in
            let prevButtons = state.lastButtons
            let prevDpad = state.lastDpadMask
            state.lastButtons = []
            state.lastDpadMask = 0
            state.mapper.reset()
            return (prevButtons, prevDpad)
        }
        guard let sink else { return }
        for (button, _) in Self.diffButtons(from: buttons, to: []) {
            sink.sendMouseButton(down: false, button: button, activeButtons: [])
        }
        let nowUs = UInt32(truncatingIfNeeded: MediaUdpSocket.monotonicNowUs())
        for (usage, _) in Self.diffDpad(from: dpad, to: 0) {
            let seq = runtime.withLock { state -> UInt16 in
                state.keySeq &+= 1
                return state.keySeq
            }
            sink.sendKeyboard(KeyboardPacket(hidUsage: usage, flags: [], modifiers: [], seq: seq, eventTimeUs: nowUs))
        }
    }

    func ensureTimerRunning() {
        runtime.withLock { state in
            guard !state.stopped, !state.timerRunning else { return }
            state.timerRunning = true
            if let existing = state.timer {
                existing.schedule(
                    deadline: .now() + .nanoseconds(Int(Self.tickIntervalNs)),
                    repeating: .nanoseconds(Int(Self.tickIntervalNs)),
                    leeway: .milliseconds(1)
                )
                return
            }
            let created = DispatchSource.makeTimerSource(queue: queue)
            created.schedule(
                deadline: .now() + .nanoseconds(Int(Self.tickIntervalNs)),
                repeating: .nanoseconds(Int(Self.tickIntervalNs)),
                leeway: .milliseconds(1)
            )
            created.setEventHandler { [weak self] in
                self?.handleTimerTickOnQueue()
            }
            created.resume()
            state.timer = created
        }
    }

    func suspendTimerIfRunning() {
        runtime.withLock { state in
            guard state.timerRunning else { return }
            state.timerRunning = false
            state.timer?.schedule(deadline: .distantFuture)
        }
    }

    static func diffButtons(from old: PointerButtonMask, to new: PointerButtonMask) -> [(UInt8, Bool)] {
        guard old != new else { return [] }
        let pairs: [(PointerButtonMask, UInt8)] = [
            (.left, 1), (.middle, 2), (.right, 3), (.back, 4), (.forward, 5)
        ]
        var out: [(UInt8, Bool)] = []
        for (bit, number) in pairs where old.contains(bit) != new.contains(bit) {
            out.append((number, new.contains(bit)))
        }
        return out
    }

    static func diffDpad(from old: UInt8, to new: UInt8) -> [(UInt16, Bool)] {
        guard old != new else { return [] }
        var out: [(UInt16, Bool)] = []
        for entry in DesktopVirtualMouseMapper.dpadArrowUsages {
            let wasDown = (old & entry.bit) != 0
            let isDown = (new & entry.bit) != 0
            if wasDown != isDown {
                out.append((entry.hidUsage, isDown))
            }
        }
        return out
    }
}
