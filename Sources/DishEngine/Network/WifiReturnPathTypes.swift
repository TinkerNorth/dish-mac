// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore

/// Wait-free holder for the live client: written on the main actor,
/// read lock-free on controller, audio capture, and Play input threads.
final class ClientRef: Sendable {
    private let box = WaitFreeBox<SatelliteClient>(nil, name: "connection.client")

    func get() -> SatelliteClient? {
        box.withValue { $0 }
    }

    func set(_ newValue: SatelliteClient?) {
        box.store(newValue)
    }
}

/// The handlers for everything the satellite sends back to a pad: the two
/// feedback paths, the two version-2 paths, and the three audio messages.
/// Kept on the connection, not the client, so a reconnect's fresh client is
/// wired the same way without the router noticing.
struct ReturnPathHandlers {
    var rumble: (@Sendable (RumbleCommand) -> Void)?
    var lightbar: (@Sendable (LightbarCommand) -> Void)?
    var triggerEffects: (@Sendable (TriggerEffectsCommand) -> Void)?
    var playerLeds: (@Sendable (PlayerLedsCommand) -> Void)?
    var speakerAudio: (@Sendable (AudioFrame) -> Void)?
    var hapticAudio: (@Sendable (AudioFrame) -> Void)?
    var micLed: (@Sendable (MicLedCommand) -> Void)?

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
