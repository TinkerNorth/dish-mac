// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import Foundation

/// Narrow per-PC health record stripped of 1 Hz telemetry so background services
/// and the menu-bar icon leaf never invalidate during steady streaming (D-82).
package struct LiveConnectionHealth: Equatable, Sendable {
    package let id: String
    package let name: String
    package let live: LinkState
    package let boundSlotIds: [String]

    package init(id: String, name: String, live: LinkState, boundSlotIds: [String]) {
        self.id = id
        self.name = name
        self.live = live
        self.boundSlotIds = boundSlotIds
    }

    package init(_ summary: ConnectionSummary) {
        id = summary.id
        name = summary.name.isEmpty ? summary.address : summary.name
        live = summary.live
        boundSlotIds = summary.boundSlotIds
    }
}

/// Narrow update health slice stripped of non-alert/badge fields.
package struct LiveUpdateHealth: Equatable, Sendable {
    package let phase: UpdatePhase
    package let required: Bool
    package let availableVersion: String

    package init(phase: UpdatePhase = .idle, required: Bool = false, availableVersion: String = "") {
        self.phase = phase
        self.required = required
        self.availableVersion = availableVersion
    }

    package init(_ status: UpdateStatus) {
        phase = status.phase
        required = status.required
        availableVersion = status.availableVersion
    }
}

/// Live health snapshot observed by app-level background services (Dock badge,
/// system notifications) and the menu-bar icon leaf without 1 Hz RTT churn (D-82).
package struct LiveHealthSnapshot: Equatable, Sendable {
    package let windowVisible: Bool
    package let connections: [LiveConnectionHealth]
    package let boundConnectionIds: Set<String>
    package let update: LiveUpdateHealth

    package init(
        windowVisible: Bool = false,
        connections: [LiveConnectionHealth] = [],
        boundConnectionIds: Set<String> = [],
        update: LiveUpdateHealth = LiveUpdateHealth()
    ) {
        self.windowVisible = windowVisible
        self.connections = connections
        self.boundConnectionIds = boundConnectionIds
        self.update = update
    }

    package init(
        windowVisible: Bool,
        connections: [ConnectionSummary],
        slots: [ControllerSlot],
        update: UpdateStatus
    ) {
        self.windowVisible = windowVisible
        self.connections = connections.map(LiveConnectionHealth.init)
        boundConnectionIds = Set(slots.compactMap(\.boundConnectionId))
        self.update = LiveUpdateHealth(update)
    }
}

/// Foreground screens that govern continuous LAN discovery policy (D-83).
package enum DiscoverySurface: Hashable {
    case home
    case controllers
    case controllerDetail
    case editBinding
    case connections
    case setupInput
    case setupDestination
}

/// What the Connections page draws beyond the rows.
package struct ConnectionsFacts: Equatable {
    package var discovered: [DiscoveredServer] = []
    package var scanning = false
    package var discoveryActive = false
    package var localNetworkDenied = false
    package var localNetworkPrimed = false
    package var pairingInFlight: Set<String> = []
    package var moonlight = MoonlightFacts()
    package var pendingForget: String?
    package var rememberedPads: [String: [String]] = [:]
    package var rejectedAddress: AddressField?

    package init() {}
}

/// The Moonlight hosts' facts: scan, pairings, phases, apps, and picked apps.
package struct MoonlightFacts: Equatable {
    package var discovered: [MoonlightHost] = []
    package var scanning = false
    package var pairingInFlight: Set<String> = []
    package var phases: [String: MoonlightSessionPhase] = [:]
    package var apps: [String: [MoonlightApp]] = [:]
    package var pickedApps: [String: String] = [:]

    package init() {}
}

/// The two typed-address fields: a satellite's IPv4[:port], a Moonlight host's address.
package enum AddressField: Equatable {
    case satellite
    case moonlight
}

/// What a paired satellite's card offers besides Forget.
package enum SatelliteRowAction: Equatable {
    case disconnect
    case cancel
    case pair
    case connect
}

/// What a Moonlight host's row offers besides Forget.
package enum MoonlightRowAction: Equatable {
    case pair
    case rePair
    case disconnect
    case reconnect
    case startSession
    case retry
    case quitApp
}

/// The open pairing card: its satellite and where its pairing stands.
package struct OpenPairing: Equatable {
    package let server: DiscoveredServer
    package let attempt: PairingAttempt

    package init(server: DiscoveredServer, attempt: PairingAttempt) {
        self.server = server
        self.attempt = attempt
    }
}

/// The Moonlight host that minted a PIN, as its row's card shows it.
package struct MoonlightPinPrompt: Equatable, Identifiable {
    package let host: MoonlightHost
    package let pin: String

    package init(host: MoonlightHost, pin: String) {
        self.host = host
        self.pin = pin
    }

    package var id: String {
        host.id
    }
}

/// Submission payload for the unified Satellite + Moonlight Custom connection UI.
package struct CustomConnectionRequest: Equatable, Sendable {
    package let proto: CustomConnectionProtocol
    package let rawAddress: String
    package let rawUdpPort: String

    package init(proto: CustomConnectionProtocol, rawAddress: String, rawUdpPort: String = "") {
        self.proto = proto
        self.rawAddress = rawAddress
        self.rawUdpPort = rawUdpPort
    }
}

/// Synchronous validation & async probe result for Custom connection submission.
package enum CustomConnectionOutcome: Equatable, Sendable {
    case connectedOrUpdated
    case openedPairing
    case cancelled
    case validationFailed(CustomAddressError)
    case invalidUdpPort
    case unreachable(host: String, proto: CustomConnectionProtocol, detail: String)
}

/// Result of editing a connection's address, carrying any migrated stable connection ID.
package struct EditAddressResult: Equatable, Sendable {
    package let outcome: CustomConnectionOutcome
    package let migratedConnectionId: String?

    package init(outcome: CustomConnectionOutcome, migratedConnectionId: String? = nil) {
        self.outcome = outcome
        self.migratedConnectionId = migratedConnectionId
    }
}

/// Modal-free unified Custom connection overlay presentation (D-83).
package struct CustomConnectionSheetState: Equatable, Sendable {
    package var isPresented = false
    package var proto: CustomConnectionProtocol = .auto
    package var isSubmitting = false
    package var initialAddress = ""
    package var initialUdpPort = ""
    package var generation = 0

    package init(
        isPresented: Bool = false,
        proto: CustomConnectionProtocol = .auto,
        isSubmitting: Bool = false,
        initialAddress: String = "",
        initialUdpPort: String = "",
        generation: Int = 0
    ) {
        self.isPresented = isPresented
        self.proto = proto
        self.isSubmitting = isSubmitting
        self.initialAddress = initialAddress
        self.initialUdpPort = initialUdpPort
        self.generation = generation
    }
}

/// What the Configure binding page draws: draft, candidate slot, and apply progress.
package struct BindingFacts: Equatable {
    package var draft: BindingDraft?
    package var candidate: ControllerSlot?
    package var progress = ApplyProgress.idle
    package internal(set) var rejected: [String: BindingTarget] = [:]
    var replaced: BindingRollback?

    package init() {}
}

/// The submitted PC and type kept available for retry after the editor closes.
package struct BindingTarget: Equatable {
    package let connectionId: String
    package let emulation: SlotEmulation

    package init(connectionId: String, emulation: SlotEmulation) {
        self.connectionId = connectionId
        self.emulation = emulation
    }

    func retryChoice(_ original: BindingChoice) -> BindingChoice {
        var next = original
        next.connectionId = connectionId
        next.emulatedType = emulation.isOverride ? emulation.type : nil
        return next
    }
}

struct BindingRollback: Equatable {
    let slotId: String
    let original: BindingChoice
    let wasBound: Bool
    let previousOverride: Int?
    let previousLastUsed: Int?
    let submitted: BindingTarget
}

/// Notice emitted when playing an app on another screen auto-binds connected
/// unbound controllers while the card stays in view (D-91).
package struct PlayAutoBindNotice: Equatable, Sendable {
    package let connectionId: String
    package let pcName: String
    package let controllerNames: [String]
    package let slotIds: [String]

    package init(connectionId: String, pcName: String, controllerNames: [String], slotIds: [String]) {
        self.connectionId = connectionId
        self.pcName = pcName
        self.controllerNames = controllerNames
        self.slotIds = slotIds
    }
}

/// A typed Moonlight address, trimmed; nil when nothing is left.
package func moonlightAddress(from text: String) -> String? {
    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    return trimmed.isEmpty ? nil : trimmed
}

/// A session is up while it is live or faltering.
func sessionIsUp(_ live: LinkState?) -> Bool {
    switch live {
    case .connected, .unstable: true
    case .found, .stale, .saved, .ready, .connecting, nil: false
    }
}

func processorZones(_ zones: DeadzoneSetting) -> GamepadInputProcessor.Deadzones {
    GamepadInputProcessor.Deadzones(stickFlat: zones.stickFlat, triggerFlat: zones.triggerFlat)
}

func keyed<Value>(_ ids: [String], _ read: (String) -> Value?) -> [String: Value] {
    Dictionary(uniqueKeysWithValues: ids.compactMap { id in read(id).map { (id, $0) } })
}

extension SlotPreferences {
    init(_ choice: BindingChoice, lightbar: Bool = true) {
        self.init(
            motion: choice.motion,
            rumble: choice.rumble,
            touchpad: choice.touchpad,
            mic: choice.mic,
            speaker: choice.speaker,
            lightbar: lightbar
        )
    }
}
