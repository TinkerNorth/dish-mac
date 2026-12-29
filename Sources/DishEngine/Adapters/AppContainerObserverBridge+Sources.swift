// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Combine
import DishCore

/// Reactive Combine subscription installers on `AppContainerObserverBridge`.
extension AppContainerObserverBridge {

    func observeSlotsAndRouting(container: AppContainer) {
        let rt = container.runtime
        let binding = container.coordinators.binding
        let slotComp = container.coordinators.slotComposition
        let picks = Publishers.CombineLatest3(
            rt.wifi.typeOverrides.statePublisher,
            rt.wifi.motionStatus.statePublisher,
            rt.prefs.slots.statePublisher
        )
        let sound = Publishers.CombineLatest3(
            rt.audio.routes.statePublisher,
            rt.audio.engine.statePublisher,
            rt.audio.mutes.statePublisher
        )
        Publishers.CombineLatest4(
            rt.input.slotsPublisher,
            rt.hub.connectionsPublisher,
            rt.hub.bindingsPublisher,
            Publishers.CombineLatest(picks, sound)
        )
        .sink { gcSlots, conns, bindings, facts in
            let (overrides, motion, prefs) = facts.0
            let (routes, audio, mutes) = facts.1
            let snap = SlotFactsSnapshot(
                overrides: overrides,
                motion: motion,
                preferences: prefs,
                routes: routes,
                audio: audio,
                mutes: mutes
            )
            slotComp.rebuildSlots(gcSlots: gcSlots, connections: conns, bindings: bindings, facts: snap)
        }
        .store(in: &cancellables)
        Publishers.CombineLatest(rt.input.slotsPublisher, rt.prefs.deadzones.statePublisher)
            .sink { slots, stored in slotComp.applyDeadzones(slots: slots, stored: stored) }
            .store(in: &cancellables)
        slotsSubject.sink { slots in binding.bindingSlotsChanged(slots) }.store(in: &cancellables)
        observeStandingAndRouting(container: container, rt: rt)
    }

    private func observeStandingAndRouting(container: AppContainer, rt: EngineRuntime) {
        let binding = container.coordinators.binding
        Publishers.Merge3(
            rt.input.slotsPublisher.map { _ in () },
            rt.wifi.connectionsPublisher.map { _ in () },
            rt.moonlight.rememberedHostsPublisher.map { _ in () }
        )
        .afterMutationSettles()
        .sink { binding.restoreStandingBindings() }
        .store(in: &cancellables)
        let switches = Publishers.CombineLatest(rt.prefs.settings.changes.prepend(()), boundPreferencesSubject.removeDuplicates())
        Publishers.CombineLatest4(rt.hub.bindingsPublisher, rt.wifi.connectionsPublisher, rt.moonlight.connectionsPublisher, switches)
            .sink { bindings, pool, hosts, sw in
                let global = rt.prefs.settings.flags
                let flags = slotFlags(bindings: bindings, global: global, preferences: sw.1)
                let snap = routeSnapshot(bindings: bindings, pool: pool, flags: flags, global: global, moonlight: hosts)
                rt.routing.publish(snap, to: rt.input.processor)
                rt.returnPaths.route(snap, global: global)
                for conn in pool.values {
                    conn.setForwardingFlags(global)
                    conn.setSlotFlags(flags)
                }
                if rt.screen.playWindow.isOpen {
                    container.coordinators.playInput.syncPlayPadChordMode()
                }
            }
            .store(in: &cancellables)
        rt.wifi.connectionsPublisher.sink { pool in
            rt.returnPaths.wire(pool)
            for conn in pool.values {
                conn.onClientChanged = { rt.routing.republish(to: rt.input.processor) }
            }
        }.store(in: &cancellables)
        rt.prefs.settings.changes.sink { rt.gate.update(rt.prefs.settings.flags) }.store(in: &cancellables)
        rt.wifi.events.sink { [weak self, weak d = container.coordinators.discovery] event in
            switch event {
            case let .pairingRequired(server): d?.beginPairing(server)
            case let .failure(failure): self?.reportFailure(failure)
            case let .pairingFailed(serverId, failure): d?.reportPairingFailure(serverId: serverId, failure)
            }
        }.store(in: &cancellables)
    }

    func observeMoonlight(container: AppContainer) {
        let rt = container.runtime
        rt.moonlight.connectionsPublisher.sink { pool in rt.moonlightFeedback.wire(pool) }.store(in: &cancellables)
        let picks = Publishers.CombineLatest3(
            rt.wifi.typeOverrides.statePublisher,
            rt.prefs.slots.statePublisher,
            rt.prefs.settings.changes.prepend(())
        )
        let hosts = Publishers.CombineLatest(rt.moonlight.rememberedHostsPublisher, rt.moonlight.connectionsPublisher)
        Publishers.CombineLatest4(rt.hub.bindingsPublisher, rt.input.slotsPublisher, picks, hosts)
            .sink { [weak self] bindings, slots, picks, hosts in
                guard let self else { return }
                let types = Dictionary(uniqueKeysWithValues: hosts.0.map { ($0.id, $0.emulatedType) })
                let desired = MoonlightDesire.desiredPads(
                    bindings: bindings,
                    hostIds: Set(hosts.0.map(\.id)).union(hosts.1.keys),
                    slots: slots,
                    overrides: picks.0,
                    hostTypes: { types[$0] ?? Int(MoonlightControllerType.auto) },
                    preferences: picks.1,
                    global: rt.prefs.settings.flags
                )
                guard desired != handlers.lastDesired else { return }
                handlers.lastDesired = desired
                rt.moonlight.applyDesired(desired)
            }
            .store(in: &cancellables)
        rt.moonlight.events.sink { [weak d = container.coordinators.discovery] event in
            d?.handleMoonlightEvent(event)
        }.store(in: &cancellables)
    }

    func observeScreenAndTelemetry(container: AppContainer) {
        let rt = container.runtime
        let playStore = container.playSession
        playStore.telemetryHudMode = rt.prefs.playTelemetry.mode
        rt.screen.setTelemetryHudEnabled(rt.prefs.playTelemetry.state)
        rt.prefs.playTelemetry.statePublisher.sink { enabled in
            let mode = rt.prefs.playTelemetry.mode
            if playStore.telemetryHudMode != mode {
                playStore.telemetryHudMode = mode
            }
            rt.screen.setTelemetryHudEnabled(enabled)
        }.store(in: &cancellables)
        liveHealthPublisher(runtime: rt).sink { next in
            if playStore.overlay.liveHealth != next {
                playStore.overlay.liveHealth = next
            }
        }.store(in: &cancellables)
        rt.telemetry.use(counts: {
            let pads = rt.input.processor.tallySnapshot()
            return InputCounts(reports: pads.reports, motion: pads.motion, sends: rt.input.processor.sent.current())
        }, clockUs: uptimeUs)
        rt.telemetry.statePublisher.sink { rates in container.diagnostics.telemetryFacts = rates }.store(in: &cancellables)
        rt.hub.hostTelemetry.statePublisher.sink { live in
            if container.connections.hostTelemetry != live {
                container.connections.hostTelemetry = live
            }
        }.store(in: &cancellables)
        rt.audio.indicator.statePublisher.sink { state in container.controllers.micIndicator = state }.store(in: &cancellables)
        rt.audio.permission.statePublisher.sink { ok in container.controllers.micPermitted = ok }.store(in: &cancellables)
    }

    func observePreferencesAndShell(container: AppContainer) {
        let rt = container.runtime
        let settings = container.settings
        let conns = container.connections
        let ctrls = container.controllers
        let lc = container.coordinators.lifecycle
        settings.preferences.crashUploadPossible = rt.crashReporting.uploadPossible
        conns.facts.localNetworkPrimed = rt.store.onboarding.localNetworkPrimed
        container.coordinators.diagnostics.refreshCrashLogPresence()
        rt.wakePipeline.wakeState.statePublisher.sink { wake in
            settings.chromeFacts.wake = wake
            settings.pageFacts.wake = wake
            ctrls.gridFacts.wake = wake
        }.store(in: &cancellables)
        rt.updates.statePublisher.sink { update in
            settings.chromeFacts.update = update
            settings.pageFacts.update = update
            container.diagnostics.supportReportFacts.update = update
            container.diagnostics.crashReportFacts.appVersion = update.currentVersion
        }.store(in: &cancellables)
        rt.updates.clock.statePublisher.sink { time in
            if settings.pageFacts.updateClock != time {
                settings.pageFacts.updateClock = time
            }
        }.store(in: &cancellables)
        rt.wifi.anyControllerRegisteringPublisher.sink { reg in
            settings.chromeFacts.controllerRegistering = reg
            ctrls.gridFacts.controllerRegistering = reg
            container.coordinators.binding.syncBindingPageFacts()
        }.store(in: &cancellables)
        rt.prefs.settings.changes.prepend(()).sink {
            let flags = rt.prefs.settings.flags
            ctrls.gridFacts.forwarding = flags
            settings.pageFacts.forwarding = flags
            conns.setupPageFacts.forwarding = flags
            if settings.preferences.lightbar != rt.prefs.settings.lightbarMode {
                settings.preferences.lightbar = rt.prefs.settings.lightbarMode
                lc.syncSettingsDerivedSlices()
            }
            container.coordinators.binding.syncBindingPageFacts()
        }.store(in: &cancellables)
        observeAppearancePrefs(rt: rt, settings: settings, lc: lc)
        observeBehaviorPrefs(rt: rt, settings: settings, lc: lc)
        observeConnectionsAndSetup(container: container, rt: rt)
    }

    private func observeAppearancePrefs(rt: EngineRuntime, settings: SettingsStore, lc: AppLifecycleCoordinator) {
        rt.prefs.device.statePublisher.sink { name in
            if settings.preferences.deviceName != name {
                settings.preferences.deviceName = name
                lc.syncSettingsDerivedSlices()
            }
            rt.wifi.deviceName = name
        }.store(in: &cancellables)
        rt.prefs.textSize.statePublisher.sink { size in
            if settings.preferences.textSize != size {
                settings.preferences.textSize = size
                lc.syncSettingsDerivedSlices()
            }
        }.store(in: &cancellables)
        rt.prefs.theme.statePublisher.sink { mode in
            if settings.preferences.theme != mode {
                settings.preferences.theme = mode
                lc.syncSettingsDerivedSlices()
            }
        }.store(in: &cancellables)
        rt.prefs.menuBar.statePublisher.sink { vis in
            if settings.preferences.showInMenuBar != vis {
                settings.preferences.showInMenuBar = vis
                lc.syncSettingsDerivedSlices()
            }
        }.store(in: &cancellables)
    }

    private func observeBehaviorPrefs(rt: EngineRuntime, settings: SettingsStore, lc: AppLifecycleCoordinator) {
        rt.prefs.background.statePublisher.sink { state in
            if settings.preferences.runInBackground != state.runInBackground {
                settings.preferences.runInBackground = state.runInBackground
                lc.syncSettingsDerivedSlices()
            }
        }.store(in: &cancellables)
        rt.prefs.keepAwake.statePublisher.sink { state in
            if settings.preferences.keepAwake != state {
                settings.preferences.keepAwake = state
                lc.syncSettingsDerivedSlices()
            }
        }.store(in: &cancellables)
        rt.crashReporting.statePublisher.sink { shared in
            if settings.preferences.crashReportsShared != shared {
                settings.preferences.crashReportsShared = shared
                lc.syncSettingsDerivedSlices()
            }
        }.store(in: &cancellables)
        rt.prefs.updates.statePublisher.sink { state in
            if settings.preferences.updateChecksEnabled != state.checksEnabled {
                settings.preferences.updateChecksEnabled = state.checksEnabled
                lc.syncSettingsDerivedSlices()
            }
        }.store(in: &cancellables)
        rt.prefs.globalStream.statePublisher.sink { stream in
            if settings.preferences.globalStreamSettings != stream {
                settings.preferences.globalStreamSettings = stream
                lc.syncSettingsDerivedSlices()
            }
        }.store(in: &cancellables)
    }

    private func observeConnectionsAndSetup(container: AppContainer, rt: EngineRuntime) {
        let conns = container.connections
        let disc = container.coordinators.discovery
        let sat = Publishers.Merge4(
            rt.wifi.discoveredServersPublisher.map { _ in () },
            rt.wifi.isScanningPublisher.map { _ in () },
            rt.wifi.pairingInFlightPublisher.map { _ in () },
            rt.wifi.localNetworkDeniedPublisher.map { _ in () }
        )
        let moon = Publishers.Merge5(
            rt.moonlight.discoveredHostsPublisher.map { _ in () },
            rt.moonlight.isScanningPublisher.map { _ in () },
            rt.moonlight.pairingInFlightPublisher.map { _ in () },
            rt.moonlight.hostAppsPublisher.map { _ in () },
            rt.moonlight.localNetworkDeniedPublisher.map { _ in () }
        )
        let active = Publishers.Merge(
            rt.wifi.isDiscoveryActivePublisher.map { _ in () },
            rt.moonlight.isDiscoveryActivePublisher.map { _ in () }
        )
        let rows = Publishers.Merge(rt.hub.connectionsPublisher.map { _ in () }, rt.moonlight.rememberedHostsPublisher.map { _ in () })
        Publishers.Merge4(sat, moon, active, rows).sink { [weak self] in
            self?.refreshConnectionsFacts(rt: rt, conns: conns)
        }.store(in: &cancellables)
        rt.wifi.pairingAttempts.statePublisher.sink { attempts in disc.followPairing(attempts) }.store(in: &cancellables)
        rt.hub.discoveredConnectionsPublisher.sink { list in
            if conns.discoveredConnections != list {
                conns.discoveredConnections = list
            }
        }.store(in: &cancellables)
        rt.wakePipeline.streamingCount.statePublisher.sink { count in
            rt.input.setStreamingActive(count > 0)
            disc.syncForegroundDiscovery()
        }.store(in: &cancellables)
        rt.wifi.localNetworkDeniedPublisher.sink { _ in disc.syncForegroundDiscovery() }.store(in: &cancellables)
        rt.moonlight.localNetworkDeniedPublisher.sink { _ in disc.syncForegroundDiscovery() }.store(in: &cancellables)
        Publishers.CombineLatest(rt.input.slotsPublisher, rt.hub.connectionsPublisher)
            .sink { pads, rows in container.coordinators.setup.followSetup(padIds: pads.map(\.id), rows: rows) }
            .store(in: &cancellables)
    }

    private func refreshConnectionsFacts(rt: EngineRuntime, conns: ConnectionsStore) {
        var facts = conns.facts
        facts.discovered = rt.wifi.discoveredServers
        facts.scanning = rt.wifi.isScanning
        facts.discoveryActive = rt.wifi.isDiscoveryActive || rt.moonlight.isDiscoveryActive
        facts.localNetworkDenied = rt.wifi.localNetworkDenied || rt.moonlight.localNetworkDenied
        facts.pairingInFlight = rt.wifi.pairingInFlight
        var moon = MoonlightFacts()
        moon.discovered = rt.moonlight.discoveredHosts
        moon.scanning = rt.moonlight.isScanning
        moon.pairingInFlight = rt.moonlight.pairingInFlight
        moon.phases = rt.moonlight.connections.mapValues(\.phase)
        moon.apps = rt.moonlight.hostApps
        moon.pickedApps = Dictionary(uniqueKeysWithValues: rt.moonlight.rememberedHosts.map { ($0.id, $0.lastAppId) })
        facts.moonlight = moon
        let names = Dictionary(uniqueKeysWithValues: rt.input.slots.map { ($0.id, $0.name) })
        let rows = rt.hub.connections.map { row in
            (row.id, rt.hub.standingSlotIds(of: row.id).map { names[$0] ?? padName(fromSlotId: $0) })
        }
        facts.rememberedPads = Dictionary(uniqueKeysWithValues: rows).filter { !$0.value.isEmpty }
        if conns.facts != facts {
            conns.facts = facts
            conns.setupPageFacts.connections = facts
        }
    }

    func observeDiagnosticsAndPaths(container: AppContainer) {
        observeDiagnosticsSources(container: container)
        observeInputPaths(container: container)
    }

    private func observeDiagnosticsSources(container: AppContainer) {
        let rt = container.runtime
        let diag = container.diagnostics
        rt.diagnostics.useSlots { container.controllers.slots }
        rt.diagnostics.useAudio { slotId in rt.audio.padDiagnostics(slotId) }
        rt.diagnostics.useBackgroundInput { rt.input.monitorsBackgroundEvents }
        rt.hub.connectionsPublisher.sink { rows in rt.recorder.observeLinks(rows) }.store(in: &cancellables)
        slotsSubject.sink { slots in rt.recorder.observeSlots(slots) }.store(in: &cancellables)
        rt.diagnostics.statePublisher.sink { snap in
            if diag.snapshot != snap {
                diag.snapshot = snap
                diag.supportReportFacts.diagnostics = snap
            }
        }.store(in: &cancellables)
        rt.diagnosticsLog.statePublisher.sink { evs in
            if diag.events != evs {
                diag.events = evs
                diag.supportReportFacts.diagnosticsEvents = evs
            }
        }.store(in: &cancellables)
        rt.inspector.statePublisher.sink { insp in
            if diag.inspectorPageFacts.inspection != insp {
                diag.inspectorPageFacts.inspection = insp
            }
        }.store(in: &cancellables)
        rt.reportPreparation.statePublisher.sink { prep in
            if diag.supportReportFacts.reportPreparation != prep {
                diag.supportReportFacts.reportPreparation = prep
            }
        }.store(in: &cancellables)
        observeControllerDbAndBench(container: container)
    }

    private func observeControllerDbAndBench(container: AppContainer) {
        let rt = container.runtime
        let diag = container.diagnostics
        rt.diagnostics.useControllerData(index: { rt.controllerDb.index.state }, status: { rt.controllerDb.state })
        rt.controllerDb.index.statePublisher.sink { index in rt.input.paths.useControllerIndex(index) }.store(in: &cancellables)
        rt.controllerDb.statePublisher.sink { status in
            if diag.controllerDbFacts != status {
                diag.controllerDbFacts = status
                diag.supportReportFacts.controllerDb = status
                container.settings.pageFacts.controllerDb = status
            }
        }.store(in: &cancellables)
        rt.outcomes.statePublisher.sink { out in
            if diag.inspectorPageFacts.outcomes != out {
                diag.inspectorPageFacts.outcomes = out
            }
        }.store(in: &cancellables)
        rt.bench.statePublisher.sink { runs in
            if diag.inspectorPageFacts.benchRuns != runs {
                diag.inspectorPageFacts.benchRuns = runs
            }
        }.store(in: &cancellables)
    }

    private func observeInputPaths(container: AppContainer) {
        let rt = container.runtime
        let diag = container.diagnostics
        let binding = container.coordinators.binding
        let slotComp = container.coordinators.slotComposition
        let paths = rt.input.paths
        paths.onTwinSlotMigrated = { old, new, identity in
            slotComp.handleTwinSlotMigrated(from: old, to: new, identity: identity)
        }
        paths.statePublisher.sink { facts in
            slotComp.applyInputPathFacts(facts)
            if diag.inspectorPageFacts.inputPaths != facts {
                diag.inspectorPageFacts.inputPaths = facts
            }
        }.store(in: &cancellables)
        paths.offers.statePublisher.sink { offers in
            container.controllers.gridFacts.directOffers = offers
            binding.syncBindingPageFacts()
        }.store(in: &cancellables)
        paths.records.sink { record in container.coordinators.diagnostics.recordInputPath(record) }.store(in: &cancellables)
        paths.buttonCheck.statePublisher.sink { facts in diag.buttonCheckFacts = facts }.store(in: &cancellables)
        paths.support.statePublisher.sink { facts in diag.supportCaptureFacts = facts }.store(in: &cancellables)
        rt.input.slotsPublisher.sink { slots in paths.slotsChanged(slots.map(\.id)) }.store(in: &cancellables)
        rt.diagnostics.useInputPaths(paths.facts(forSlot:), tick: paths.sampleRawRatesNow)
        rt.telemetry.useTick(paths.sampleRawRatesNow)
    }

    func installLifecycle(_ lifecycle: LifecycleSignals, lifecycleCoordinator lc: AppLifecycleCoordinator) {
        lifecycle.willSleep.sink { lc.prepareForSleep() }.store(in: &cancellables)
        lifecycle.didWake.sink { lc.resumeAfterWake() }.store(in: &cancellables)
        lifecycle.willTerminate.sink { lc.prepareToQuit() }.store(in: &cancellables)
        lifecycle.didHide.sink { lc.setAppHidden(true) }.store(in: &cancellables)
        lifecycle.didUnhide.sink { lc.setAppHidden(false) }.store(in: &cancellables)
        lifecycle.didBecomeActive.sink { lc.handleDidBecomeActive() }.store(in: &cancellables)
        lifecycle.didResignActive.sink { lc.handleDidResignActive() }.store(in: &cancellables)
        lifecycle.didMiniaturize.sink { lc.setWindowMiniaturized(true) }.store(in: &cancellables)
        lifecycle.didDeminiaturize.sink { lc.setWindowMiniaturized(false) }.store(in: &cancellables)
        lifecycle.screensDidSleep.sink { lc.handleDisplaysDidSleep() }.store(in: &cancellables)
        lifecycle.screensDidWake.sink { lc.handleDisplaysDidWake() }.store(in: &cancellables)
    }

    func applySources(
        slotId: String,
        connectionId: String,
        container: AppContainer
    ) -> [AnyPublisher<ApplyEvent, Never>] {
        let rt = container.runtime
        let binding = container.coordinators.binding
        let rejected = rt.wifi.slotRegistrationFailed.filter { $0 == slotId }.map { _ in ApplyEvent.hostRejected }
        let linkUp = rt.hub.connectionsPublisher
            .compactMap { rows in rows.first { $0.id == connectionId }?.live }
            .filter(sessionIsUp)
            .map { _ in ApplyEvent.putSent }
        let padLeft = rt.input.slotsPublisher.filter { slots in
            let targetId = binding.resolveCurrentSlotId(slotId)
            return !slots.contains { $0.id == targetId }
        }.map { _ in ApplyEvent.padGone }
        let confirmed = rt.wifi.connectionsPublisher
            .map { $0[connectionId] }
            .removeDuplicates { $0 === $1 }
            .map { conn -> AnyPublisher<ApplyEvent, Never> in
                guard let conn else { return Empty().eraseToAnyPublisher() }
                return conn.applyCountPublisher(of: slotId).dropFirst().map { _ in ApplyEvent.hostConfirmed }.eraseToAnyPublisher()
            }
            .switchToLatest()
            .eraseToAnyPublisher()
        return [confirmed, rejected.eraseToAnyPublisher(), linkUp.eraseToAnyPublisher(), padLeft.eraseToAnyPublisher()]
    }
}
