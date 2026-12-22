// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import Foundation

// MARK: - Controller capabilities + battery (UX surface)

/// What a physical controller's *hardware* exposes, detected once at attach.
/// Distinct from `FeatureSettings`, which is whether the *user* wants each
/// feature forwarded. The slot card shows capabilities as chips so the player
/// can see at a glance that, e.g., their DualSense's gyro was detected — the
/// "gyro detected" feedback every comparable tool (DS4Windows, Steam Input)
/// surfaces.
package struct ControllerCapabilities: Hashable {
    package var hasMotion = false
    package var hasTouchpad = false
    package var hasRumble = false
    /// The controller's haptics have motors in both triggers
    /// (`GCHapticsLocality.leftTrigger` and `.rightTrigger`), which only the
    /// bench drives: no host sends this Mac trigger rumble of its own.
    package var hasTriggerRumble = false
    /// The controller has an addressable RGB light bar (`GCController.light`).
    /// Drives the "Lightbar" capability chip and the `capLightbar` bit in the
    /// REST controller descriptor's caps word.
    package var hasLightbar = false
    package var hasBattery = false
    /// The pad takes the DualSense adaptive-trigger effects.
    package var hasTriggerEffects = false
    /// The pad has player-indicator LEDs the framework drives by player index.
    package var hasPlayerLeds = false
    /// The pad's own audio function is reachable on this Mac (USB): a
    /// microphone to capture from, a speaker to play to, and on a DualSense
    /// the two haptics lanes.
    package var hasMic = false
    package var hasSpeaker = false
    package var hasHapticLanes = false
    /// The pad sources at least one of the protocol 4 extended buttons
    /// (`ProtocolConstants.extButton*`): the `extendedButtons` claim.
    package var hasExtendedButtons = false

    package init(
        hasMotion: Bool = false,
        hasTouchpad: Bool = false,
        hasRumble: Bool = false,
        hasTriggerRumble: Bool = false,
        hasLightbar: Bool = false,
        hasBattery: Bool = false,
        hasTriggerEffects: Bool = false,
        hasPlayerLeds: Bool = false,
        hasMic: Bool = false,
        hasSpeaker: Bool = false,
        hasHapticLanes: Bool = false,
        hasExtendedButtons: Bool = false
    ) {
        self.hasMotion = hasMotion
        self.hasTouchpad = hasTouchpad
        self.hasRumble = hasRumble
        self.hasTriggerRumble = hasTriggerRumble
        self.hasLightbar = hasLightbar
        self.hasBattery = hasBattery
        self.hasTriggerEffects = hasTriggerEffects
        self.hasPlayerLeds = hasPlayerLeds
        self.hasMic = hasMic
        self.hasSpeaker = hasSpeaker
        self.hasHapticLanes = hasHapticLanes
        self.hasExtendedButtons = hasExtendedButtons
    }

    /// The pad's audio function folded in, once the route is known.
    package func withAudio(_ route: PadAudioFunction?) -> ControllerCapabilities {
        var next = self
        next.hasMic = route?.hasMic ?? false
        next.hasSpeaker = route?.hasSpeaker ?? false
        next.hasHapticLanes = route?.hasHapticLanes ?? false
        return next
    }

    package static let none = ControllerCapabilities()
}

/// Charging state for the slot-card battery pill. Maps from
/// `GCDeviceBattery.State`; the raw wire value is in `SatelliteClient`.
package enum BatteryChargeState: Hashable {
    case unknown, discharging, charging, full
}

/// Live battery reading shown in the slot card. `level` is 0...100, or nil
/// when the controller reports state but not a percentage.
package struct BatteryReading: Hashable {
    package var level: Int?
    package var state: BatteryChargeState = .unknown

    package init(level: Int? = nil, state: BatteryChargeState = .unknown) {
        self.level = level
        self.state = state
    }
}

// MARK: - Controller slots (matches MainUiState.kt)

package struct ControllerSlot: Identifiable, Hashable {
    package let id: String
    package let name: String
    package var boundConnectionId: String?
    package var boundStatus: ConnectionSummary?
    /// Hardware capabilities detected at attach.
    package var capabilities: ControllerCapabilities = .none
    /// Most recent battery reading, nil until the first sample arrives.
    package var battery: BatteryReading?
    /// How a bound slot is emulated and what else it could be; nil unbound.
    package var emulation: SlotEmulation?
    /// What the emulated type carries; nil until the catalog is read.
    package var typeFeatures: TypeFeatureFacts?
    /// What the bound satellite carries; nil until its probe is read.
    package var hostProbe: HostProbeFacts?
    /// The satellite's word on this binding's motion; nil before an apply.
    package var motionStatus: MotionBackendStatus?
    /// The controller's own switches, beneath the global ones.
    package var preferences = SlotPreferences()
    /// Where the pad's own audio stands; nil until the audio catalog is read.
    package var audioRoute: AudioRouteVerdict?
    /// What the controller's audio is doing; nil unbound.
    package var audio: ControllerAudioState?
    /// The user muted this controller's microphone (in memory only).
    package var micMuted = false
    /// The Steam Controller trackpads the pad has, which decide the
    /// touchpad picker's choices and default.
    package var trackpads = SteamTrackpads.none
    /// The pad's family, the word the Controllers card shows for its link.
    package var family = PadFamily.other
    /// Whether the physical controller is attached right now (false for remembered offline controllers).
    package var isConnected = true

    package init(
        id: String,
        name: String,
        boundConnectionId: String? = nil,
        boundStatus: ConnectionSummary? = nil,
        capabilities: ControllerCapabilities = .none,
        battery: BatteryReading? = nil,
        emulation: SlotEmulation? = nil,
        typeFeatures: TypeFeatureFacts? = nil,
        hostProbe: HostProbeFacts? = nil,
        motionStatus: MotionBackendStatus? = nil,
        preferences: SlotPreferences = SlotPreferences(),
        audioRoute: AudioRouteVerdict? = nil,
        audio: ControllerAudioState? = nil,
        micMuted: Bool = false,
        family: PadFamily = .other,
        isConnected: Bool = true
    ) {
        self.id = id
        self.name = name
        self.boundConnectionId = boundConnectionId
        self.boundStatus = boundStatus
        self.capabilities = capabilities
        self.battery = battery
        self.emulation = emulation
        self.typeFeatures = typeFeatures
        self.hostProbe = hostProbe
        self.motionStatus = motionStatus
        self.preferences = preferences
        self.audioRoute = audioRoute
        self.audio = audio
        self.micMuted = micMuted
        self.family = family
        self.isConnected = isConnected
    }
}
