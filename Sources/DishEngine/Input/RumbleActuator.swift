// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import CoreHaptics
import Darwin
import Foundation
import GameController

/// The two actuators one command drives, left and right: the motors in the
/// handles (the strong, low-frequency one in the left) or the ones in the
/// triggers.
struct HapticPair: Equatable {
    let left: GCHapticsLocality
    let right: GCHapticsLocality

    static let handles = HapticPair(left: .leftHandle, right: .rightHandle)
    static let triggers = HapticPair(left: .leftTrigger, right: .rightTrigger)
}

/// Per-controller haptic actuator: `GCController.haptics` and two
/// `CHHapticEngine`s, one per side of the pair. Each motor keeps a persistent
/// `CHHapticAdvancedPatternPlayer` for its hold duration and modulates rumble
/// intensity in place via `sendParameters(.hapticIntensityControl)` instead of
/// rebuilding XPC players on every intensity change; a zero level stops
/// playback while retaining the cached player. Vibration only.
final class RumbleActuator {
    private let controller: GCController
    private var leftMotor: HapticMotor?
    private var rightMotor: HapticMotor?

    /// Nil when the controller vends no engine at either locality.
    init?(controller: GCController, at pair: HapticPair) {
        guard let haptics = controller.haptics else { return nil }
        self.controller = controller
        leftMotor = haptics.createEngine(withLocality: pair.left).flatMap(HapticMotor.init(engine:))
        rightMotor = haptics.createEngine(withLocality: pair.right).flatMap(HapticMotor.init(engine:))
        if leftMotor == nil, rightMotor == nil {
            return nil
        }
    }

    func shutdown() {
        leftMotor?.shutdown()
        rightMotor?.shutdown()
        leftMotor = nil
        rightMotor = nil
    }

    static let maxHoldMs: UInt16 = 1500

    static func holdSeconds(durationMs: UInt16) -> TimeInterval {
        let capped = durationMs == 0 ? maxHoldMs : min(durationMs, maxHoldMs)
        return TimeInterval(capped) / 1000.0
    }

    /// Each side's level, normalised from the wire's 0...65535 to
    /// CoreHaptics' 0...1: a rumble's strong level on the left handle and its
    /// weak level on the right.
    func apply(left: UInt16, right: UInt16, durationMs: UInt16) {
        let duration = Self.holdSeconds(durationMs: durationMs)
        leftMotor?.drive(magnitude: left, duration: duration)
        rightMotor?.drive(magnitude: right, duration: duration)
    }
}

/// What a motor does with one command on its persistent `CHHapticAdvancedPatternPlayer`.
enum MotorStep: Equatable {
    case update(intensity: Float)
    case rebuild(duration: TimeInterval, intensity: Float)
    case stop
}

/// How an existing persistent `CHHapticAdvancedPatternPlayer` restarts its hold
/// window when a new non-zero command arrives at the same duration.
enum PlaybackRestartAction: Equatable {
    case seekOnly
    case seekAndStart
}

let hapticCompletionSafetyMarginNs: UInt64 = 10_000_000

func playbackRestartAction(
    wasPlaying: Bool,
    completed: Bool,
    nowNs: UInt64,
    expiresAtNs: UInt64
) -> PlaybackRestartAction {
    guard wasPlaying, !completed, nowNs &+ hapticCompletionSafetyMarginNs < expiresAtNs else {
        return .seekAndStart
    }
    return .seekOnly
}

func motorStep(playerDuration: TimeInterval?, magnitude: UInt16, duration: TimeInterval) -> MotorStep {
    guard magnitude > 0 else { return .stop }
    let intensity = Float(magnitude) / 65535.0
    if playerDuration == duration {
        return .update(intensity: intensity)
    }
    return .rebuild(duration: duration, intensity: intensity)
}

/// One motor's engine and persistent `CHHapticAdvancedPatternPlayer`.
private final class HapticMotor {
    private let engine: CHHapticEngine
    private var player: (any CHHapticAdvancedPatternPlayer)?
    private var playerDuration: TimeInterval?
    private var isPlaying = false
    private var expiresAtNs: UInt64 = 0
    private let playerCompleted = AtomicBool(false)
    private let needsRebuild = AtomicBool(false)

    init?(engine: CHHapticEngine) {
        let rebuildFlag = needsRebuild
        engine.resetHandler = { [weak engine] in
            rebuildFlag.set(true)
            try? engine?.start()
        }
        engine.stoppedHandler = { _ in
            rebuildFlag.set(true)
        }
        do {
            try engine.start()
        } catch {
            return nil
        }
        self.engine = engine
    }

    func shutdown() {
        discardPlayer()
        engine.stop(completionHandler: nil)
    }

    func drive(magnitude: UInt16, duration: TimeInterval) {
        if needsRebuild.getAndSet(false) {
            discardPlayer()
            try? engine.start()
        }
        switch motorStep(playerDuration: player == nil ? nil : playerDuration, magnitude: magnitude, duration: duration) {
        case .stop:
            stopPlayback()
        case let .update(intensity):
            applyIntensity(intensity, duration: duration)
        case let .rebuild(newDuration, intensity):
            rebuildAndStart(duration: newDuration, intensity: intensity, retrying: false)
        }
    }

    private func applyIntensity(_ intensity: Float, duration: TimeInterval) {
        guard let player else {
            rebuildAndStart(duration: duration, intensity: intensity, retrying: false)
            return
        }
        let now = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
        let action = playbackRestartAction(
            wasPlaying: isPlaying,
            completed: playerCompleted.get(),
            nowNs: now,
            expiresAtNs: expiresAtNs
        )
        do {
            try sendIntensity(intensity, to: player)
            try player.seek(toOffset: 0)
            if action == .seekAndStart {
                playerCompleted.set(false)
                try player.start(atTime: CHHapticTimeImmediate)
            }
            isPlaying = true
            expiresAtNs = now &+ UInt64(duration * 1_000_000_000)
        } catch {
            try? engine.start()
            rebuildAndStart(duration: duration, intensity: intensity, retrying: true)
        }
    }

    private func rebuildAndStart(duration: TimeInterval, intensity: Float, retrying: Bool) {
        discardPlayer()
        guard let fresh = makeAdvancedPlayer(duration: duration) else {
            if !retrying {
                try? engine.start()
                rebuildAndStart(duration: duration, intensity: intensity, retrying: true)
            }
            return
        }
        player = fresh
        playerDuration = duration
        do {
            playerCompleted.set(false)
            try sendIntensity(intensity, to: fresh)
            try fresh.seek(toOffset: 0)
            try fresh.start(atTime: CHHapticTimeImmediate)
            isPlaying = true
            expiresAtNs = clock_gettime_nsec_np(CLOCK_UPTIME_RAW) &+ UInt64(duration * 1_000_000_000)
        } catch {
            discardPlayer()
            if !retrying {
                try? engine.start()
                rebuildAndStart(duration: duration, intensity: intensity, retrying: true)
            }
        }
    }

    private func sendIntensity(_ intensity: Float, to player: any CHHapticAdvancedPatternPlayer) throws {
        let param = CHHapticDynamicParameter(parameterID: .hapticIntensityControl, value: intensity, relativeTime: 0)
        try player.sendParameters([param], atTime: CHHapticTimeImmediate)
    }

    private func stopPlayback() {
        try? player?.stop(atTime: CHHapticTimeImmediate)
        isPlaying = false
        expiresAtNs = 0
        playerCompleted.set(false)
    }

    private func discardPlayer() {
        try? player?.stop(atTime: CHHapticTimeImmediate)
        player = nil
        playerDuration = nil
        isPlaying = false
        expiresAtNs = 0
        playerCompleted.set(false)
    }

    private func makeAdvancedPlayer(duration: TimeInterval) -> (any CHHapticAdvancedPatternPlayer)? {
        let intensity = CHHapticEventParameter(parameterID: .hapticIntensity, value: 1.0)
        let sharpness = CHHapticEventParameter(parameterID: .hapticSharpness, value: 0.5)
        let event = CHHapticEvent(
            eventType: .hapticContinuous,
            parameters: [intensity, sharpness],
            relativeTime: 0,
            duration: duration
        )
        guard let pattern = try? CHHapticPattern(events: [event], parameters: []),
              let advanced = try? engine.makeAdvancedPlayer(with: pattern) else { return nil }
        let completedFlag = playerCompleted
        advanced.completionHandler = { _ in
            completedFlag.set(true)
        }
        return advanced
    }
}
