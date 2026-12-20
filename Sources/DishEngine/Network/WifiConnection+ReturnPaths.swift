// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import Foundation

/// The handlers for everything the satellite sends back to a pad: the two
/// feedback paths, the two version-2 paths, and the three audio messages.
/// Kept on the connection, not the client, so a reconnect's fresh client is
/// wired the same way without the router noticing. The audio messages go
/// through the connection's table, to the pad that holds the frame's index.
struct ReturnPathHandlers {
    var rumble: ((RumbleCommand) -> Void)?
    var lightbar: ((LightbarCommand) -> Void)?
    var triggerEffects: ((TriggerEffectsCommand) -> Void)?
    var playerLeds: ((PlayerLedsCommand) -> Void)?
    var speakerAudio: ((AudioFrame) -> Void)?
    var hapticAudio: ((AudioFrame) -> Void)?
    var micLed: ((MicLedCommand) -> Void)?

    @MainActor
    init(audio: PadAudioTable) {
        apply(audio: audio.snapshot())
    }

    /// Rebinds the three audio return-path closures to an immutable 16-slot
    /// snapshot so the receive queue resolves a frame by array index with zero locks.
    mutating func apply(audio snapshot: [PadAudioHandlers?]) {
        speakerAudio = { @Sendable frame in
            let index = Int(frame.controllerIndex)
            guard snapshot.indices.contains(index) else { return }
            snapshot[index]?.speaker(frame)
        }
        hapticAudio = { @Sendable frame in
            let index = Int(frame.controllerIndex)
            guard snapshot.indices.contains(index) else { return }
            snapshot[index]?.haptic(frame)
        }
        micLed = { @Sendable command in
            let index = Int(command.controllerIndex)
            guard snapshot.indices.contains(index) else { return }
            snapshot[index]?.micLed(command)
        }
    }

    /// One post of the whole set to the client's receive loop.
    func install(on client: SatelliteClient) {
        client.updateHandlers { handlers in
            handlers.rumble = rumble
            handlers.lightbar = lightbar
            handlers.triggerEffects = triggerEffects
            handlers.playerLeds = playerLeds
            handlers.speakerAudio = speakerAudio
            handlers.hapticAudio = hapticAudio
            handlers.micLed = micLed
        }
    }
}

/// One pad's audio handlers on a satellite: its two lanes and its lamp.
struct PadAudioHandlers: Sendable {
    let speaker: @Sendable (AudioFrame) -> Void
    let haptic: @Sendable (AudioFrame) -> Void
    let micLed: @Sendable (MicLedCommand) -> Void
}

/// Main-actor table of per-slot audio handlers, published to the receive queue
/// as an immutable fixed-size 16-slot snapshot through `SatelliteClient.handlerMail`
/// so downstream `MSG_SPEAKER_AUDIO`, `MSG_HAPTIC_AUDIO`, and `MSG_MIC_LED`
/// frames take zero locks on `Receive`.
@MainActor
final class PadAudioTable {
    private var slots = [PadAudioHandlers?](repeating: nil, count: ProtocolConstants.maxControllersPerConnection)

    @discardableResult
    func set(_ pad: PadAudioHandlers?, for controllerIndex: Int) -> [PadAudioHandlers?] {
        guard slots.indices.contains(controllerIndex) else { return slots }
        slots[controllerIndex] = pad
        return slots
    }

    func snapshot() -> [PadAudioHandlers?] {
        slots
    }

    func handlers(for controllerIndex: UInt8) -> PadAudioHandlers? {
        let index = Int(controllerIndex)
        guard slots.indices.contains(index) else { return nil }
        return slots[index]
    }
}

extension WifiConnection {

    // MARK: - Return paths

    /// The router's routes for this connection's indices, captured by the
    /// four feedback handlers and kept for a reconnect's fresh client.
    func setFeedbackRoutes(_ routes: FeedbackRoutes) {
        returnPaths.rumble = routes.rumble
        returnPaths.lightbar = routes.lightbar
        returnPaths.triggerEffects = routes.triggerEffects
        returnPaths.playerLeds = routes.playerLeds
        if let client {
            returnPaths.install(on: client)
        }
    }

    func setRumbleHandler(_ handler: @escaping (RumbleCommand) -> Void) {
        returnPaths.rumble = handler
        client?.onRumble = handler
    }

    func setLightbarHandler(_ handler: @escaping (LightbarCommand) -> Void) {
        returnPaths.lightbar = handler
        client?.onLightbar = handler
    }

    func setTriggerEffectsHandler(_ handler: @escaping (TriggerEffectsCommand) -> Void) {
        returnPaths.triggerEffects = handler
        client?.onTriggerEffects = handler
    }

    func setPlayerLedsHandler(_ handler: @escaping (PlayerLedsCommand) -> Void) {
        returnPaths.playerLeds = handler
        client?.onPlayerLeds = handler
    }

    /// One pad's audio handlers on its index, or none once it lets go.
    /// Publishes the updated immutable snapshot to the live client's lock-free
    /// handler mailbox so the receive thread never takes a lock per audio frame.
    func setPadAudio(_ pad: PadAudioHandlers?, controllerIndex: Int) {
        let snapshot = padAudio.set(pad, for: controllerIndex)
        returnPaths.apply(audio: snapshot)
        if let client {
            returnPaths.install(on: client)
        }
    }

    var hasRumbleHandler: Bool {
        returnPaths.rumble != nil
    }

    var hasLightbarHandler: Bool {
        returnPaths.lightbar != nil
    }

    var hasTriggerEffectsHandler: Bool {
        returnPaths.triggerEffects != nil
    }

    var hasPlayerLedsHandler: Bool {
        returnPaths.playerLeds != nil
    }
}
