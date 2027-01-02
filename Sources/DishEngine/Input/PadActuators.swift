// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import Foundation
import GameController

/// Carries a value the compiler cannot see is `Sendable` into another concurrency domain or a
/// `TrackedLock`. The value must be immutable, synchronise itself, or have one owner at a time.
struct UncheckedTransfer<Value>: @unchecked Sendable {
    let value: Value
}

/// The controllers as the feedback queue drives them: each slot's controller
/// as the main actor last filed it, the rumble actuators made for its handles
/// and its triggers on first use, and a Direct pad's own output where it
/// drives its own rumble. Owned by the feedback queue: filings hop to it and
/// the actuators it hands out run on it, so nothing here waits on the main
/// thread.
final class PadActuators: @unchecked Sendable {
    let queue: DispatchQueue
    private var controllers: [String: GCController] = [:]
    private var rumblers: [String: RumbleActuator] = [:]
    private var triggerRumblers: [String: RumbleActuator] = [:]
    private var outputs: [String: DirectOutput] = [:]

    init(queue: DispatchQueue) {
        self.queue = queue
    }

    /// Files the slot's controller, or none once it goes, on the queue.
    func file(_ controller: GCController?, for slotId: String) {
        let transfer = UncheckedTransfer(value: controller)
        queue.async { self.store(transfer.value, for: slotId) }
    }

    /// Files the output that takes the slot's rumble, or none, on the queue.
    func fileOutput(_ output: DirectOutput?, for slotId: String) {
        queue.async { self.outputs[slotId] = output }
    }

    /// Stops every active rumble motor (handles, triggers, and Direct outputs)
    /// asynchronously on the feedback queue (`X-21`).
    func stopAllRumble(shutdownEngines: Bool = false) {
        queue.async { [self] in
            stopAllOnQueue(shutdownEngines: shutdownEngines)
        }
    }

    /// Bounded synchronous stop of every active rumble motor before process exit (`X-21`).
    func stopAllRumbleBeforeQuit() {
        let done = DispatchSemaphore(value: 0)
        queue.async { [self] in
            stopAllOnQueue(shutdownEngines: true)
            done.signal()
        }
        _ = done.wait(timeout: .now() + .milliseconds(150))
    }

    private func stopAllOnQueue(shutdownEngines: Bool) {
        for output in outputs.values {
            output.rumble(strong: 0, weak: 0, durationMs: 0)
        }
        for rumbler in rumblers.values {
            rumbler.apply(left: 0, right: 0, durationMs: 0)
            if shutdownEngines {
                rumbler.shutdown()
            }
        }
        for triggerRumbler in triggerRumblers.values {
            triggerRumbler.apply(left: 0, right: 0, durationMs: 0)
            if shutdownEngines {
                triggerRumbler.shutdown()
            }
        }
        if shutdownEngines {
            rumblers.removeAll()
            triggerRumblers.removeAll()
        }
    }

    /// The queue's half: a different controller under the slot drops the
    /// old one's engines.
    private func store(_ controller: GCController?, for slotId: String) {
        guard controllers[slotId] !== controller else { return }
        rumblers.removeValue(forKey: slotId)?.shutdown()
        triggerRumblers.removeValue(forKey: slotId)?.shutdown()
        controllers[slotId] = controller
    }

    var actuators: FeedbackActuators {
        FeedbackActuators(
            rumble: { [self] slotId, strong, weak, durationMs in
                rumble(slotId, strong: strong, weak: weak, durationMs: durationMs)
            },
            lightbar: { [self] slotId, red, green, blue in
                guard let light = controllers[slotId]?.light else { return }
                light.color = GCColor(red: Float(red) / 255.0, green: Float(green) / 255.0, blue: Float(blue) / 255.0)
            },
            triggerEffects: { [self] slotId, command in
                guard let dualSense = controllers[slotId]?.extendedGamepad as? GCDualSenseGamepad else { return }
                GameControllerInput.play(DualSenseTriggerEffect.decode(command.left), on: dualSense.leftTrigger)
                GameControllerInput.play(DualSenseTriggerEffect.decode(command.right), on: dualSense.rightTrigger)
            },
            playerLeds: { [self] slotId, player in
                controllers[slotId]?.playerIndex = GameControllerInput.playerIndex(for: player)
            },
            triggerRumble: { [self] slotId, left, right, durationMs in
                triggerRumbler(for: slotId)?.apply(left: left, right: right, durationMs: durationMs)
            },
            lightbarShown: { [self] slotId in
                controllers[slotId]?.light.map { lightbarColor($0.color) }
            },
            playerShown: { [self] slotId in
                controllers[slotId].map { GameControllerInput.player(for: $0.playerIndex) }
            }
        )
    }

    /// A pad that drives its own rumble report takes it; any other rides its
    /// controller's engines.
    private func rumble(_ slotId: String, strong: UInt16, weak: UInt16, durationMs: UInt16) {
        if let output = outputs[slotId] {
            return output.rumble(strong: strong, weak: weak, durationMs: durationMs)
        }
        rumbler(for: slotId)?.apply(left: strong, right: weak, durationMs: durationMs)
    }

    /// A pad without haptics takes no actuator and its rumble is dropped.
    private func rumbler(for slotId: String) -> RumbleActuator? {
        if let existing = rumblers[slotId] {
            return existing
        }
        guard let controller = controllers[slotId], let fresh = RumbleActuator(controller: controller, at: .handles) else { return nil }
        rumblers[slotId] = fresh
        return fresh
    }

    /// A pad whose haptics name no trigger motors takes no actuator.
    private func triggerRumbler(for slotId: String) -> RumbleActuator? {
        if let existing = triggerRumblers[slotId] {
            return existing
        }
        guard let controller = controllers[slotId], let fresh = RumbleActuator(controller: controller, at: .triggers) else { return nil }
        triggerRumblers[slotId] = fresh
        return fresh
    }
}

/// A framework colour as the light bar's bytes, each channel rounded.
func lightbarColor(_ color: GCColor) -> LightbarColor {
    LightbarColor(r: lightbarByte(color.red), g: lightbarByte(color.green), b: lightbarByte(color.blue))
}

private func lightbarByte(_ channel: Float) -> UInt8 {
    UInt8(clamping: Int((min(max(channel, 0), 1) * 255).rounded()))
}
