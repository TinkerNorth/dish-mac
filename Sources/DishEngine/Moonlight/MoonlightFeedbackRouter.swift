// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Combine
import DishCore
import Foundation

/// How a host's feedback reaches a pad: `PadFeedback` on `ThreadRole.feedback`
/// in production (zero `@MainActor` hop), recorders in tests.
struct MoonlightFeedbackActuators: Sendable {
    var rumble: @Sendable (_ deviceId: String, _ strong: UInt16, _ weak: UInt16, _ durationMs: UInt16) -> Void
    var lightbar: @Sendable (_ deviceId: String, _ r: UInt8, _ g: UInt8, _ b: UInt8) -> Void
    /// Optional pre-resolved `PadFeedback` so production posts straight onto the
    /// pad's lock-free `FeedbackPad` without hopping to `@MainActor`.
    var padFeedback: PadFeedback?

    @MainActor
    static func live(_ input: GameControllerInput) -> MoonlightFeedbackActuators {
        MoonlightFeedbackActuators(
            rumble: { _, _, _, _ in },
            lightbar: { _, _, _, _ in },
            padFeedback: input.feedback
        )
    }
}

/// Lock-free mailbox slot carrying the current feedback handler from `@MainActor`
/// to `ThreadRole.moonlightUdp` (single reader) with zero locks.
final class MoonlightFeedbackSlot: @unchecked Sendable {
    private final class HandlerBox {
        let handler: @Sendable (MoonlightEvent) -> Void

        init(_ handler: @escaping @Sendable (MoonlightEvent) -> Void) {
            self.handler = handler
        }
    }

    private let mail = Mailbox<HandlerBox>()
    /// Owned exclusively by `ThreadRole.moonlightUdp`.
    private var active: (@Sendable (MoonlightEvent) -> Void)?

    func set(_ handler: @escaping @Sendable (MoonlightEvent) -> Void) {
        mail.post(HandlerBox(handler))
    }

    func deliver(_ event: MoonlightEvent) {
        if let fresh = mail.take() {
            active = fresh.handler
        }
        active?(event)
    }
}

/// Per-pad lock-free Moonlight feedback handoff from `ThreadRole.moonlightUdp`
/// to `ThreadRole.feedback`: packs body rumble, trigger rumble, and RGB LED
/// into atomic words and folds `MoonlightRumbleMix` exclusively on the
/// dedicated feedback queue (zero locks, zero `Task { @MainActor }` spawns).
final class MoonlightFeedbackPad: @unchecked Sendable {
    private static let pendingBit: Int64 = 1 << 62

    let slotId: String
    private let queue: DispatchQueue
    private let dispatchRumble: @Sendable (_ strong: UInt16, _ weak: UInt16, _ durationMs: UInt16) -> Void
    private let dispatchLightbar: @Sendable (_ r: UInt8, _ g: UInt8, _ b: UInt8) -> Void
    private let dispatchTriggerEffects: @Sendable (_ command: TriggerEffectsCommand) -> Void
    private let dispatchPlayerLeds: @Sendable (_ player: Int) -> Void

    private let bodyRumbleWord = AtomicWord.allocate(0)
    private let triggerRumbleWord = AtomicWord.allocate(0)
    private let lightbarWord = AtomicWord.allocate(0)
    private let playerWord = AtomicWord.allocate(0)
    private let triggerMail = Mailbox<TriggerEffectsBox>()
    private let hasActiveRumble = AtomicBool(false)

    /// Owned exclusively by `queue` (`ThreadRole.feedback`).
    private var mix = MoonlightRumbleMix()

    init(
        slotId: String,
        queue: DispatchQueue,
        rumble: @escaping @Sendable (_ strong: UInt16, _ weak: UInt16, _ durationMs: UInt16) -> Void,
        lightbar: @escaping @Sendable (_ r: UInt8, _ g: UInt8, _ b: UInt8) -> Void,
        triggerEffects: @escaping @Sendable (_ command: TriggerEffectsCommand) -> Void = { _ in },
        playerLeds: @escaping @Sendable (_ player: Int) -> Void = { _ in }
    ) {
        self.slotId = slotId
        self.queue = queue
        dispatchRumble = rumble
        dispatchLightbar = lightbar
        dispatchTriggerEffects = triggerEffects
        dispatchPlayerLeds = playerLeds
    }

    deinit {
        bodyRumbleWord.deallocate()
        triggerRumbleWord.deallocate()
        lightbarWord.deallocate()
        playerWord.deallocate()
    }

    func postBodyRumble(strong: UInt16, weak: UInt16) {
        if strong > 0 || weak > 0 {
            hasActiveRumble.set(true)
        }
        let packed = (Int64(strong) << 16) | Int64(weak)
        guard bodyRumbleWord.exchange(Self.pendingBit | packed) & Self.pendingBit == 0 else { return }
        queue.async { [self] in drainRumble() }
    }

    func postTriggerRumble(left: UInt16, right: UInt16) {
        if left > 0 || right > 0 {
            hasActiveRumble.set(true)
        }
        let packed = (Int64(left) << 16) | Int64(right)
        guard triggerRumbleWord.exchange(Self.pendingBit | packed) & Self.pendingBit == 0 else { return }
        queue.async { [self] in drainRumble() }
    }

    /// Resets per-motor rumble mix and stops active motors with `(0, 0, 0)`
    /// whenever this pad had non-zero rumble active (`X-21`).
    func stopRumble() {
        _ = bodyRumbleWord.exchange(0)
        _ = triggerRumbleWord.exchange(0)
        let shouldStop = hasActiveRumble.getAndSet(false)
        queue.async { [self] in
            let wasNonZero = mix.mixed.strong > 0 || mix.mixed.weak > 0
            mix = MoonlightRumbleMix()
            if shouldStop || wasNonZero {
                dispatchRumble(0, 0, 0)
            }
        }
    }

    func postLightbar(r: UInt8, g: UInt8, b: UInt8) {
        let packed = (Int64(r) << 16) | (Int64(g) << 8) | Int64(b)
        guard lightbarWord.exchange(Self.pendingBit | packed) & Self.pendingBit == 0 else { return }
        queue.async { [self] in drainLightbar() }
    }

    func postTriggerEffects(_ command: TriggerEffectsCommand) {
        guard triggerMail.post(TriggerEffectsBox(command)) else { return }
        queue.async { [self] in drainTriggerEffects() }
    }

    func postPlayerLeds(mask: UInt8) {
        let player = PlayerLedsCommand(controllerIndex: 0, ledMask: mask).playerNumber
        guard playerWord.exchange(Self.pendingBit | Int64(player)) & Self.pendingBit == 0 else { return }
        queue.async { [self] in drainPlayerLeds() }
    }

    private func drainRumble() {
        var changed = false
        let body = bodyRumbleWord.exchange(0)
        if body & Self.pendingBit != 0 {
            let strong = UInt16(truncatingIfNeeded: body >> 16)
            let weak = UInt16(truncatingIfNeeded: body)
            mix = mix.withBody(strong: strong, weak: weak)
            changed = true
        }
        let triggers = triggerRumbleWord.exchange(0)
        if triggers & Self.pendingBit != 0 {
            let left = UInt16(truncatingIfNeeded: triggers >> 16)
            let right = UInt16(truncatingIfNeeded: triggers)
            mix = mix.withTriggers(left: left, right: right)
            changed = true
        }
        guard changed else { return }
        let mixed = mix.mixed
        hasActiveRumble.set(mixed.strong > 0 || mixed.weak > 0)
        dispatchRumble(mixed.strong, mixed.weak, MoonlightFeedbackRouter.rumbleHoldMs)
    }

    private func drainLightbar() {
        let word = lightbarWord.exchange(0)
        guard word & Self.pendingBit != 0 else { return }
        dispatchLightbar(
            UInt8(truncatingIfNeeded: word >> 16),
            UInt8(truncatingIfNeeded: word >> 8),
            UInt8(truncatingIfNeeded: word)
        )
    }

    private func drainTriggerEffects() {
        guard let box = triggerMail.take() else { return }
        dispatchTriggerEffects(box.command)
    }

    private func drainPlayerLeds() {
        let word = playerWord.exchange(0)
        guard word & Self.pendingBit != 0 else { return }
        dispatchPlayerLeds(Int(word & ~Self.pendingBit))
    }
}

/// Immutable per-host feedback snapshot indexed by Moonlight controller number
/// (`0..<4`), mirroring `FeedbackRoutes` for Satellite so `ThreadRole.moonlightUdp`
/// resolves and gates every event with zero locks and zero `@MainActor` hops.
private struct MoonlightHostFeedbackRoutes: Sendable {
    struct Entry: Sendable {
        let pad: MoonlightFeedbackPad
        let flags: ForwardingFlags
    }

    let byController: [Entry?]
    let global: ForwardingFlags

    func handle(_ event: MoonlightEvent) {
        switch event {
        case let .rumble(controller, low, high):
            guard let entry = entry(for: controller), ReturnPathRouting.shouldVibrate(flags: entry.flags) else { return }
            entry.pad.postBodyRumble(strong: low, weak: high)
        case let .rumbleTriggers(controller, left, right):
            guard let entry = entry(for: controller), ReturnPathRouting.shouldVibrate(flags: entry.flags) else { return }
            entry.pad.postTriggerRumble(left: left, right: right)
        case let .rgbLed(controller, red, green, blue):
            let command = LightbarCommand(controllerIndex: UInt8(truncatingIfNeeded: controller), r: red, g: green, b: blue)
            guard let entry = entry(for: controller) else { return }
            var effective = global
            effective.lightbar = effective.lightbar && entry.flags.lightbar
            guard ReturnPathRouting.shouldApply(lightbar: command, flags: effective) else { return }
            entry.pad.postLightbar(r: red, g: green, b: blue)
        case let .adaptiveTriggers(controller, _, _, _, left, right):
            guard let entry = entry(for: controller), ReturnPathRouting.shouldVibrate(flags: entry.flags) else { return }
            let cmd = TriggerEffectsCommand(
                controllerIndex: UInt8(truncatingIfNeeded: controller),
                left: Array(left.prefix(ProtocolConstants.triggerEffectBlockBytes)),
                right: Array(right.prefix(ProtocolConstants.triggerEffectBlockBytes))
            )
            entry.pad.postTriggerEffects(cmd)
        case let .playerLeds(controller, mask):
            guard let entry = entry(for: controller), global.lightbar, entry.flags.lightbar else { return }
            entry.pad.postPlayerLeds(mask: mask)
        case .motionRequest, .hdrMode, .termination, .unknown:
            break
        }
    }

    private func entry(for controller: UInt16) -> Entry? {
        let index = Int(controller)
        guard byController.indices.contains(index) else { return nil }
        return byController[index]
    }
}

/// What a Moonlight host says back, landed on the pad bound to the number
/// it names; the sibling of ReturnPathRouter. Body rumble and trigger
/// rumble are two host streams onto one pad's two motors, folded per motor
/// (never last-writer-wins, never a sum) behind the controller's Rumble
/// switch; the lamp follows the Light bar setting. All routing, flags, and
/// per-pad mix ownership stay off `ThreadRole.moonlightUdp` (zero locks,
/// zero `Task { @MainActor }` spawns on the UDP transport thread).
@MainActor
final class MoonlightFeedbackRouter {
    nonisolated static let rumbleHoldMs: UInt16 = 1500

    private let actuators: MoonlightFeedbackActuators
    private let gate: ForwardingGate
    private let table: RoutingTable
    private let feedbackQueue = ThreadRole.feedback.queue(label: "dish.moonlight.feedback", qos: .userInteractive)
    private final class ObserverCleanup: Sendable {
        let remove: @Sendable () -> Void
        init(_ remove: @escaping @Sendable () -> Void) {
            self.remove = remove
        }

        deinit { remove() }
    }

    private var pool: [String: MoonlightConnection] = [:]
    private var pads: [String: MoonlightFeedbackPad] = [:]
    private var hostSubscriptions: [String: AnyCancellable] = [:]
    private var activeRumbleSlots: Set<String> = []
    private var streamingHostIds: Set<String> = []
    private var observerCleanup: ObserverCleanup?

    init(actuators: MoonlightFeedbackActuators, gate: ForwardingGate, table: RoutingTable) {
        self.actuators = actuators
        self.gate = gate
        self.table = table
        let tableId = table.addObserver { [weak self] in
            if Thread.isMainThread {
                MainActor.assumeIsolated { self?.reinstallAll() }
            } else {
                Task { @MainActor [weak self] in self?.reinstallAll() }
            }
        }
        let gateId = gate.addObserver { [weak self] in
            if Thread.isMainThread {
                MainActor.assumeIsolated { self?.reinstallAll() }
            } else {
                Task { @MainActor [weak self] in self?.reinstallAll() }
            }
        }
        observerCleanup = ObserverCleanup {
            table.removeObserver(tableId)
            gate.removeObserver(gateId)
        }
    }

    /// Wire every host in the pool, forget ones that left, and publish fresh
    /// immutable lock-free routes whenever the pool, pads, routing, or flags change.
    func wire(_ pool: [String: MoonlightConnection]) {
        self.pool = pool
        for id in Array(hostSubscriptions.keys) where pool[id] == nil {
            hostSubscriptions.removeValue(forKey: id)
        }
        for (id, conn) in pool where hostSubscriptions[id] == nil {
            hostSubscriptions[id] = conn.changed.sink { [weak self, weak conn] in
                guard let self, let conn else { return }
                install(on: conn)
                syncActiveRumbleSlots()
            }
        }
        reinstallAll()
    }

    private func reinstallAll() {
        for conn in pool.values {
            install(on: conn)
        }
        syncActiveRumbleSlots()
    }

    private func syncActiveRumbleSlots() {
        let snapshot = table.current()
        var nextActive: Set<String> = []
        var nextStreaming: Set<String> = []
        for (id, conn) in pool {
            if conn.isStreaming {
                nextStreaming.insert(id)
            } else if streamingHostIds.contains(id) {
                for pad in conn.link.pads {
                    pads[pad.slotId]?.stopRumble()
                }
            }
            if case .failed = conn.phase {
                continue
            }
            for pad in conn.link.pads {
                let flags = snapshot.bySlot[pad.slotId]?.flags ?? ForwardingFlags()
                if ReturnPathRouting.shouldVibrate(flags: flags) {
                    nextActive.insert(pad.slotId)
                }
            }
        }
        streamingHostIds = nextStreaming
        for departed in activeRumbleSlots.subtracting(nextActive) {
            pads[departed]?.stopRumble()
        }
        activeRumbleSlots = nextActive
    }

    private func install(on conn: MoonlightConnection) {
        let snapshot = table.current()
        let global = gate.snapshot()
        var byController = [MoonlightHostFeedbackRoutes.Entry?](repeating: nil, count: MoonlightProtocol.maxPads)
        for pad in conn.link.pads where byController.indices.contains(Int(pad.number)) {
            let flags = snapshot.bySlot[pad.slotId]?.flags ?? ForwardingFlags()
            let feedbackPad = feedbackPad(for: pad.slotId)
            byController[Int(pad.number)] = MoonlightHostFeedbackRoutes.Entry(pad: feedbackPad, flags: flags)
        }
        let routes = MoonlightHostFeedbackRoutes(byController: byController, global: global)
        conn.setFeedbackHandler { event in
            routes.handle(event)
        }
    }

    private func feedbackPad(for slotId: String) -> MoonlightFeedbackPad {
        if let existing = pads[slotId] {
            return existing
        }
        let made: MoonlightFeedbackPad
        if let liveFeedback = actuators.padFeedback {
            let target = liveFeedback.pad(for: slotId)
            made = MoonlightFeedbackPad(
                slotId: slotId,
                queue: feedbackQueue,
                rumble: { strong, weak, durationMs in
                    target.post(rumble: RumbleCommand(
                        controllerIndex: 0,
                        strongMagnitude: strong,
                        weakMagnitude: weak,
                        durationMs: durationMs
                    ))
                },
                lightbar: { r, g, b in
                    target.post(lightbar: LightbarCommand(controllerIndex: 0, r: r, g: g, b: b))
                },
                triggerEffects: { command in
                    target.post(triggerEffects: command)
                },
                playerLeds: { player in
                    target.post(player: player)
                }
            )
        } else {
            let actuators = actuators
            made = MoonlightFeedbackPad(
                slotId: slotId,
                queue: feedbackQueue,
                rumble: { strong, weak, durationMs in
                    actuators.rumble(slotId, strong, weak, durationMs)
                },
                lightbar: { r, g, b in
                    actuators.lightbar(slotId, r, g, b)
                }
            )
        }
        pads[slotId] = made
        return made
    }
}
