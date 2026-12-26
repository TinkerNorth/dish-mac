// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import Foundation

/// What one controller's audio needs: where its frames go (its satellite and
/// the controller index it holds there, none for a pad no host carries) and
/// what decides them.
package struct AudioBinding {
    package let slotId: String
    package let connection: WifiConnection?
    package let controllerIndex: Int
    package let route: PadAudioFunction?
    package let facts: AudioFacts

    package init(slotId: String, connection: WifiConnection?, controllerIndex: Int, route: PadAudioFunction?, facts: AudioFacts) {
        self.slotId = slotId
        self.connection = connection
        self.controllerIndex = controllerIndex
        self.route = route
        self.facts = facts
    }
}

/// Where the inspector's test tone plays: the pad's speaker pair, or its
/// haptics lanes.
package enum ToneLane: Hashable {
    case speaker
    case haptics
}

/// What one controller's audio is doing, for the chips and the diagnostics.
package struct ControllerAudioState: Hashable {
    package var plan = AudioPlan.silent
    /// The lamp state the game asked for, rendered by the UI: the DualSense
    /// lamp itself is beyond GameController on a Mac.
    package var micLed: MicLedState?
    /// The lane the inspector's test tone plays on right now, nil while none.
    package var tone: ToneLane?
    /// The inspector's microphone meter, while it listens.
    package var micMeter: MicLevel?
    /// The system refused the pad's output, or its microphone, at the
    /// endpoint the route names now; the satellite's descriptor follows.
    package var playbackRefused = false
    package var captureRefused = false

    package init(
        plan: AudioPlan = .silent,
        micLed: MicLedState? = nil,
        tone: ToneLane? = nil,
        micMeter: MicLevel? = nil,
        playbackRefused: Bool = false,
        captureRefused: Bool = false
    ) {
        self.plan = plan
        self.micLed = micLed
        self.tone = tone
        self.micMeter = micMeter
        self.playbackRefused = playbackRefused
        self.captureRefused = captureRefused
    }
}
