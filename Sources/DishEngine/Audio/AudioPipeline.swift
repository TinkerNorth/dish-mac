// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Combine
import DishCore
import DishKernel
import Foundation

/// What the audio pipeline takes from the system, replaceable in tests.
struct AudioDependencies {
    var ports: AudioPortFactory
    var functions: PadAudioFunctionSource
    var permission: MicPermissionGate

    @MainActor
    static func live() -> AudioDependencies {
        AudioDependencies(
            ports: CoreAudioPorts(),
            functions: PadAudioFunctionSource(asyncRead: CoreAudioDeviceCatalog.devices),
            permission: MicPermissionGate()
        )
    }
}

/// Controller audio wired to the app, built once by `AppContainer`: the pads'
/// USB audio functions become a route per slot, every bound slot's facts
/// fold into the bindings the engine applies, a bound pad's descriptor
/// claims follow its route, and the app-wide microphone word is derived
/// from the engine's state. Nothing here is started; the owner starts it.
@MainActor
final class AudioPipeline {

    /// The USB audio functions of the pads the system sees.
    let functions: PadAudioFunctionSource
    /// The controllers whose microphone the user muted, in memory only.
    let mutes = MicMuteStore()
    /// The system's leave to capture a microphone.
    let permission: MicPermissionGate
    let engine: ControllerAudioEngine
    /// Every pad's route, bound or not, keyed by slot id.
    let routes: Composer<[String: PadAudioRoute]>
    /// The app-wide microphone word, from every bound controller's plan.
    let indicator: Composer<MicIndicatorState>

    private let hub: ConnectionHub
    private let input: GameControllerInput
    private var cancellables = Set<AnyCancellable>()

    init(
        hub: ConnectionHub,
        wifi: WifiConnectionManager,
        input: GameControllerInput,
        slotPreferences: SlotPreferenceStore,
        dependencies: AudioDependencies,
        ticker: any MainActorTicker = TimerTicker()
    ) {
        self.hub = hub
        self.input = input
        functions = dependencies.functions
        permission = dependencies.permission
        engine = ControllerAudioEngine(ports: dependencies.ports, ticker: ticker)
        routes = Composer(input.slotsPublisher, functions.statePublisher, initial: [:], transform: audioRoutes)
        indicator = Composer(engine.statePublisher, initial: .hidden, transform: micIndicatorState)
        observeBindings(wifi: wifi, slotPreferences: slotPreferences)
        observeClaims()
        observeRefusals(wifi: wifi)
        observeDepartures()
    }

    /// Starts following the audio device list and re-reads the permission.
    func start() {
        functions.start()
        permission.refresh()
    }

    func stop() {
        cancellables.removeAll()
        functions.stop()
        engine.apply([])
    }

    /// A controller's mic switched on asks the system once while it has not
    /// answered; a refusal reads back through the permission chip.
    func requestMicrophoneLeave() {
        permission.refresh()
        if !permission.state {
            permission.request()
        }
    }

    /// One pad's audio for the Diagnostics window.
    func padDiagnostics(_ slotId: String) -> PadAudioDiagnostics {
        PadAudioDiagnostics(route: routes.state[slotId], state: engine.state[slotId], counters: engine.counters(for: slotId))
    }

    /// The chip's one action: every live microphone mutes together, every
    /// muted one comes back together.
    func toggleAllMics() {
        let armed = engine.state.filter(\.value.plan.micArmed).map(\.key)
        switch micToggleAll(indicator.state) {
        case .muteAll: mutes.setMuted(true, for: armed)
        case .unmuteAll: mutes.setMuted(false, for: armed)
        case .nothing: break
        }
    }

    /// The engine follows the bindings, the pool, the routes, the switches,
    /// the mutes and the permission; the summaries are the trigger for a
    /// session or a host verdict that changed. The emitted values are used,
    /// not the properties: `@Published` delivers before the write lands.
    private func observeBindings(wifi: WifiConnectionManager, slotPreferences: SlotPreferenceStore) {
        let gates = Publishers.CombineLatest3(slotPreferences.statePublisher, mutes.statePublisher, permission.statePublisher)
        let triggers = Publishers.CombineLatest(hub.connectionsPublisher, gates)
        Publishers.CombineLatest4(hub.bindingsPublisher, wifi.connectionsPublisher, routes.statePublisher, triggers)
            .sink { [weak self] bindings, pool, routes, rest in
                let (preferences, mutes, permitted) = rest.1
                self?.engine.apply(
                    audioBindings(
                        bindings: bindings,
                        pool: pool,
                        routes: routes,
                        preferences: preferences,
                        mutes: mutes,
                        permitted: permitted
                    )
                )
            }
            .store(in: &cancellables)
    }

    /// A bound pad's claims follow its route, so the audio caps land when
    /// the pad's USB audio enumerates after its HID did. Settled, so the
    /// hub's bindings already hold the emitted value.
    private func observeClaims() {
        Publishers.CombineLatest3(input.slotsPublisher, routes.statePublisher, hub.bindingsPublisher)
            .afterMutationSettles()
            .sink { [weak self] pads, routes, bindings in
                guard let self else { return }
                for pad in pads where bindings[pad.id] != nil {
                    hub.setCapabilities(slotId: pad.id, pad.capabilities.withAudio(routes[pad.id]?.function))
                }
            }
            .store(in: &cancellables)
    }

    /// An output or a microphone the system refused withdraws the pad's caps
    /// from its satellite's descriptor: the host streams on the strength of a
    /// cap alone, so an endpoint the Mac cannot open is not promised. The
    /// table ignores a word that changes nothing, so this converges.
    private func observeRefusals(wifi: WifiConnectionManager) {
        Publishers.CombineLatest3(engine.statePublisher, hub.bindingsPublisher, wifi.connectionsPublisher)
            .sink { states, bindings, pool in
                for (slotId, connectionId) in bindings {
                    guard let conn = pool[connectionId] else { continue }
                    let state = states[slotId] ?? ControllerAudioState()
                    conn.setAudioRefusals(playback: state.playbackRefused, capture: state.captureRefused, for: slotId)
                }
            }
            .store(in: &cancellables)
    }

    /// A pad that left takes its mute with it.
    private func observeDepartures() {
        input.slotsPublisher
            .sink { [weak self] pads in self?.mutes.retainOnly(Set(pads.map(\.id))) }
            .store(in: &cancellables)
    }
}

/// Every pad's route from the functions the system sees.
func audioRoutes(pads: [GameControllerInput.Slot], functions: [PadAudioFunction]) -> [String: PadAudioRoute] {
    padAudioRoutes(pads: pads.map { AudioRouteCandidate(slotId: $0.id, family: $0.family) }, functions: functions)
}

/// One bound controller's audio facts: its route, its own switches, the
/// host's verdict and the session, the system's leave and the mute.
func audioFacts(
    route: PadAudioRoute?,
    preferences: SlotPreferences,
    host: HostAudioVerdict,
    live: Bool,
    permitted: Bool,
    muted: Bool
) -> AudioFacts {
    AudioFacts(
        routeMic: route?.function?.hasMic ?? false,
        routeSpeaker: route?.function?.hasSpeaker ?? false,
        routeHapticLanes: route?.function?.hasHapticLanes ?? false,
        micOn: preferences.mic,
        speakerOn: preferences.speaker,
        host: host,
        live: live,
        micPermitted: permitted,
        muted: muted
    )
}

/// The engine's bindings, in slot order: every bound slot its satellite
/// carries, on the controller index it holds there, and every other pad
/// with an audio function, carried by no host, so the inspector's tests
/// still reach it.
@MainActor
func audioBindings(
    bindings: [String: String],
    pool: [String: WifiConnection],
    routes: [String: PadAudioRoute],
    preferences: [String: SlotPreferences],
    mutes: Set<String>,
    permitted: Bool
) -> [AudioBinding] {
    let slotIds = Set(bindings.keys).union(routes.keys).sorted()
    return slotIds.compactMap { slotId in
        let gates = AudioGates(preferences: preferences[slotId] ?? SlotPreferences(), permitted: permitted, muted: mutes.contains(slotId))
        let carried = bindings[slotId].flatMap { pool[$0] }.flatMap { carriedBinding(slotId, on: $0, routes: routes, gates: gates) }
        return carried ?? hostlessBinding(slotId, routes: routes, gates: gates)
    }
}

/// A slot's own switches, the system's leave and the mute.
struct AudioGates {
    let preferences: SlotPreferences
    let permitted: Bool
    let muted: Bool
}

/// Nil while the satellite does not carry the slot yet.
@MainActor
private func carriedBinding(
    _ slotId: String,
    on conn: WifiConnection,
    routes: [String: PadAudioRoute],
    gates: AudioGates
) -> AudioBinding? {
    guard let index = conn.controllerIndex(of: slotId) else { return nil }
    let facts = audioFacts(
        route: routes[slotId],
        preferences: gates.preferences,
        host: conn.hostAudio,
        live: conn.hasLiveSession,
        permitted: gates.permitted,
        muted: gates.muted
    )
    return AudioBinding(slotId: slotId, connection: conn, controllerIndex: index, route: routes[slotId]?.function, facts: facts)
}

/// No host, so no voice and no claim: only the inspector's tests open the
/// pad's endpoints. Nil for a pad with no audio function.
private func hostlessBinding(_ slotId: String, routes: [String: PadAudioRoute], gates: AudioGates) -> AudioBinding? {
    guard let function = routes[slotId]?.function else { return nil }
    let facts = audioFacts(
        route: routes[slotId],
        preferences: gates.preferences,
        host: .none,
        live: false,
        permitted: gates.permitted,
        muted: gates.muted
    )
    return AudioBinding(slotId: slotId, connection: nil, controllerIndex: 0, route: function, facts: facts)
}

/// The app-wide word: how many microphones are armed and how many deliver.
func micIndicatorState(_ states: [String: ControllerAudioState]) -> MicIndicatorState {
    let plans = states.values.map(\.plan)
    return micIndicator(armed: plans.filter(\.micArmed).count, delivering: plans.filter(\.capture).count)
}
