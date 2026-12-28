// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Combine
import DishCore
import Foundation

extension AppModel {

    // MARK: - Wiring

    func observeSlots() {
        let picks = Publishers.CombineLatest3(
            wifi.typeOverrides.statePublisher,
            wifi.motionStatus.statePublisher,
            slotPreferences.statePublisher
        )
        let sound = Publishers.CombineLatest3(audio.routes.statePublisher, audio.engine.statePublisher, audio.mutes.statePublisher)
        Publishers.CombineLatest4(
            input.slotsPublisher,
            hub.connectionsPublisher,
            hub.bindingsPublisher,
            Publishers.CombineLatest(picks, sound)
        )
        .sink { [weak self] gcSlots, connections, bindings, facts in
            let (overrides, motion, preferences) = facts.0
            let (routes, audio, mutes) = facts.1
            let snapshot = SlotFactsSnapshot(
                overrides: overrides,
                motion: motion,
                preferences: preferences,
                routes: routes,
                audio: audio,
                mutes: mutes
            )
            self?.rebuildSlots(gcSlots: gcSlots, connections: connections, bindings: bindings, facts: snapshot)
        }
        .store(in: &cancellables)
    }

    func observeMicIndicator() {
        audio.indicator.statePublisher
            .sink { [weak self] state in self?.micIndicator = state }
            .store(in: &cancellables)
        audio.permission.statePublisher
            .sink { [weak self] permitted in self?.micPermitted = permitted }
            .store(in: &cancellables)
    }

    /// The flight recorder reads what the UI renders; the window's source
    /// reads the slot list the same way.
    func observeDiagnostics() {
        diagnostics.useSlots { [weak self] in self?.slots ?? [] }
        diagnostics.useAudio { [weak self] slotId in self?.audio.padDiagnostics(slotId) }
        diagnostics.useBackgroundInput { [weak self] in self?.input.monitorsBackgroundEvents ?? false }
        hub.connectionsPublisher
            .sink { [weak self] rows in self?.recorder.observeLinks(rows) }
            .store(in: &cancellables)
        slotsSubject
            .sink { [weak self] slots in self?.recorder.observeSlots(slots) }
            .store(in: &cancellables)
    }

    /// The table and every connection's switches follow the bindings, the
    /// two pools, the global switches and the per-controller ones.
    func observeRoutingTable() {
        let globalSwitches = settings.changes.prepend(())
        let switches = Publishers.CombineLatest(globalSwitches, boundPreferencesSubject.removeDuplicates())
        Publishers.CombineLatest4(hub.bindingsPublisher, wifi.connectionsPublisher, moonlight.connectionsPublisher, switches)
            .sink { [weak self] bindings, pool, hosts, switches in
                self?.refreshRouting(bindings: bindings, pool: pool, hosts: hosts, preferences: switches.1)
            }
            .store(in: &cancellables)
    }

    /// One fold feeds both the hot path's table and the descriptors: a
    /// changed claim re-sends a live slot's descriptor whole.
    private func refreshRouting(
        bindings: [String: String],
        pool: [String: WifiConnection],
        hosts: [String: MoonlightConnection],
        preferences: [String: SlotPreferences]
    ) {
        let global = settings.flags
        let flags = slotFlags(bindings: bindings, global: global, preferences: preferences)
        let snapshot = routeSnapshot(bindings: bindings, pool: pool, flags: flags, global: global, moonlight: hosts)
        routing.publish(snapshot, to: input.processor)
        returnPaths.route(snapshot, global: global)
        for conn in pool.values {
            conn.setForwardingFlags(global)
            conn.setSlotFlags(flags)
        }
        if screen.playWindow.isOpen {
            syncPlayPadChordMode()
        }
    }

    func observeReturnPathWiring() {
        wifi.connectionsPublisher
            .sink { [weak self] pool in
                self?.returnPaths.wire(pool)
                self?.followClients(pool)
            }
            .store(in: &cancellables)
    }

    /// A feed's route holds its connection's live client, so a connect or a
    /// teardown hands every pad its route again.
    private func followClients(_ pool: [String: WifiConnection]) {
        for conn in pool.values {
            conn.onClientChanged = { [weak self] in
                guard let self else { return }
                routing.republish(to: input.processor)
            }
        }
    }

    func observeEvents() {
        wifi.events
            .sink { [weak self] event in self?.handle(event) }
            .store(in: &cancellables)
    }

    private func handle(_ event: ConnectionEvent) {
        switch event {
        case let .pairingRequired(server): beginPairing(server)
        case let .failure(failure): report(failure)
        case let .pairingFailed(serverId, failure): reportPairingFailure(serverId: serverId, failure)
        }
    }

    func report(_ failure: ConnectionFailure) {
        lastFailure = failure
        failures.send(failure)
    }
}
