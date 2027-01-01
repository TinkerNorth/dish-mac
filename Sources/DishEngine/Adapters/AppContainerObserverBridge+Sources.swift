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
        .sink { [weak slotComp] gcSlots, conns, bindings, facts in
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
            slotComp?.rebuildSlots(gcSlots: gcSlots, connections: conns, bindings: bindings, facts: snap)
        }
        .store(in: &cancellables)
        Publishers.CombineLatest(rt.input.slotsPublisher, rt.prefs.deadzones.statePublisher)
            .sink { [weak slotComp] slots, stored in slotComp?.applyDeadzones(slots: slots, stored: stored) }
            .store(in: &cancellables)
        slotsSubject.sink { [weak binding] slots in binding?.bindingSlotsChanged(slots) }.store(in: &cancellables)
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
        .sink { [weak binding] in binding?.restoreStandingBindings() }
        .store(in: &cancellables)
        let switches = Publishers.CombineLatest(rt.prefs.settings.changes.prepend(()), boundPreferencesSubject.removeDuplicates())
        Publishers.CombineLatest4(rt.hub.bindingsPublisher, rt.wifi.connectionsPublisher, rt.moonlight.connectionsPublisher, switches)
            .sink { [weak container] bindings, pool, hosts, sw in
                guard let container else { return }
                let rt = container.runtime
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
        observeWifiPoolAndEvents(container: container, rt: rt)
    }

    private func observeWifiPoolAndEvents(container: AppContainer, rt: EngineRuntime) {
        rt.wifi.connectionsPublisher.sink { [weak container] pool in
            guard let rt = container?.runtime else { return }
            rt.returnPaths.wire(pool)
            let routing = rt.routing
            let processor = rt.input.processor
            for conn in pool.values {
                conn.onClientChanged = { [weak routing, weak processor] in
                    guard let routing, let processor else { return }
                    routing.republish(to: processor)
                }
            }
        }.store(in: &cancellables)
        rt.prefs.settings.changes.sink { [weak gate = rt.gate, weak settings = rt.prefs.settings] in
            guard let settings else { return }
            gate?.update(settings.flags)
        }.store(in: &cancellables)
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
        rt.moonlight.connectionsPublisher.sink { [weak fb = rt.moonlightFeedback] pool in fb?.wire(pool) }.store(in: &cancellables)
        let picks = Publishers.CombineLatest3(
            rt.wifi.typeOverrides.statePublisher,
            rt.prefs.slots.statePublisher,
            rt.prefs.settings.changes.prepend(())
        )
        let hosts = Publishers.CombineLatest(rt.moonlight.rememberedHostsPublisher, rt.moonlight.connectionsPublisher)
        Publishers.CombineLatest4(rt.hub.bindingsPublisher, rt.input.slotsPublisher, picks, hosts)
            .sink { [weak self, weak container] bindings, slots, picks, hosts in
                guard let self, let rt = container?.runtime else { return }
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
        rt.prefs.playTelemetry.statePublisher.sink { [weak container] enabled in
            guard let container else { return }
            let mode = container.runtime.prefs.playTelemetry.mode
            if container.playSession.telemetryHudMode != mode {
                container.playSession.telemetryHudMode = mode
            }
            container.runtime.screen.setTelemetryHudEnabled(enabled)
        }.store(in: &cancellables)
        liveHealthPublisher(runtime: rt).sink { [weak playStore] next in
            if playStore?.overlay.liveHealth != next {
                playStore?.overlay.liveHealth = next
            }
        }.store(in: &cancellables)
        let processor = rt.input.processor
        rt.telemetry.use(counts: { [weak processor] in
            guard let processor else { return InputCounts() }
            let pads = processor.tallySnapshot()
            return InputCounts(reports: pads.reports, motion: pads.motion, sends: processor.sent.current())
        }, clockUs: uptimeUs)
        let diag = container.diagnostics
        let ctrls = container.controllers
        rt.telemetry.statePublisher.sink { [weak diag] rates in diag?.telemetryFacts = rates }.store(in: &cancellables)
        rt.hub.hostTelemetry.statePublisher.sink { [weak conns = container.connections] live in
            if conns?.hostTelemetry != live {
                conns?.hostTelemetry = live
            }
        }.store(in: &cancellables)
        rt.audio.indicator.statePublisher.sink { [weak ctrls] state in ctrls?.micIndicator = state }.store(in: &cancellables)
        rt.audio.permission.statePublisher.sink { [weak ctrls] ok in ctrls?.micPermitted = ok }.store(in: &cancellables)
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
        rt.wakePipeline.wakeState.statePublisher.sink { [weak settings, weak ctrls] wake in
            settings?.chromeFacts.wake = wake
            settings?.pageFacts.wake = wake
            ctrls?.gridFacts.wake = wake
        }.store(in: &cancellables)
        rt.updates.statePublisher.sink { [weak settings, weak diag = container.diagnostics] update in
            settings?.chromeFacts.update = update
            settings?.pageFacts.update = update
            diag?.supportReportFacts.update = update
            diag?.crashReportFacts.appVersion = update.currentVersion
        }.store(in: &cancellables)
        rt.updates.clock.statePublisher.sink { [weak settings] time in
            if settings?.pageFacts.updateClock != time {
                settings?.pageFacts.updateClock = time
            }
        }.store(in: &cancellables)
        let binding = container.coordinators.binding
        rt.wifi.anyControllerRegisteringPublisher.sink { [weak settings, weak ctrls, weak binding] reg in
            settings?.chromeFacts.controllerRegistering = reg
            ctrls?.gridFacts.controllerRegistering = reg
            binding?.syncBindingPageFacts()
        }.store(in: &cancellables)
        rt.prefs.settings.changes.prepend(()).sink { [weak container] in
            guard let container else { return }
            let feature = container.runtime.prefs.settings
            container.controllers.gridFacts.forwarding = feature.flags
            container.settings.pageFacts.forwarding = feature.flags
            container.connections.setupPageFacts.forwarding = feature.flags
            if container.settings.preferences.lightbar != feature.lightbarMode {
                container.settings.preferences.lightbar = feature.lightbarMode
                container.coordinators.lifecycle.syncSettingsDerivedSlices()
            }
            container.coordinators.binding.syncBindingPageFacts()
        }.store(in: &cancellables)
        observeAppearancePrefs(rt: rt, settings: settings, lc: lc)
        observeBehaviorPrefs(rt: rt, settings: settings, lc: lc)
        observeConnectionsAndSetup(container: container, rt: rt)
    }

    private func observeAppearancePrefs(rt: EngineRuntime, settings: SettingsStore, lc: AppLifecycleCoordinator) {
        rt.prefs.device.statePublisher.sink { [weak settings, weak lc, weak wifi = rt.wifi] name in
            if settings?.preferences.deviceName != name {
                settings?.preferences.deviceName = name
                lc?.syncSettingsDerivedSlices()
            }
            wifi?.deviceName = name
        }.store(in: &cancellables)
        rt.prefs.textSize.statePublisher.sink { [weak settings, weak lc] size in
            if settings?.preferences.textSize != size {
                settings?.preferences.textSize = size
                lc?.syncSettingsDerivedSlices()
            }
        }.store(in: &cancellables)
        rt.prefs.theme.statePublisher.sink { [weak settings, weak lc] mode in
            if settings?.preferences.theme != mode {
                settings?.preferences.theme = mode
                lc?.syncSettingsDerivedSlices()
            }
        }.store(in: &cancellables)
        rt.prefs.menuBar.statePublisher.sink { [weak settings, weak lc] vis in
            if settings?.preferences.showInMenuBar != vis {
                settings?.preferences.showInMenuBar = vis
                lc?.syncSettingsDerivedSlices()
            }
        }.store(in: &cancellables)
    }

    private func observeBehaviorPrefs(rt: EngineRuntime, settings: SettingsStore, lc: AppLifecycleCoordinator) {
        rt.prefs.background.statePublisher.sink { [weak settings, weak lc] state in
            if settings?.preferences.runInBackground != state.runInBackground {
                settings?.preferences.runInBackground = state.runInBackground
                lc?.syncSettingsDerivedSlices()
            }
        }.store(in: &cancellables)
        rt.prefs.keepAwake.statePublisher.sink { [weak settings, weak lc] state in
            if settings?.preferences.keepAwake != state {
                settings?.preferences.keepAwake = state
                lc?.syncSettingsDerivedSlices()
            }
        }.store(in: &cancellables)
        rt.crashReporting.statePublisher.sink { [weak settings, weak lc] shared in
            if settings?.preferences.crashReportsShared != shared {
                settings?.preferences.crashReportsShared = shared
                lc?.syncSettingsDerivedSlices()
            }
        }.store(in: &cancellables)
        rt.prefs.updates.statePublisher.sink { [weak settings, weak lc] state in
            if settings?.preferences.updateChecksEnabled != state.checksEnabled {
                settings?.preferences.updateChecksEnabled = state.checksEnabled
                lc?.syncSettingsDerivedSlices()
            }
        }.store(in: &cancellables)
        rt.prefs.globalStream.statePublisher.sink { [weak settings, weak lc] stream in
            if settings?.preferences.globalStreamSettings != stream {
                settings?.preferences.globalStreamSettings = stream
                lc?.syncSettingsDerivedSlices()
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
        Publishers.Merge4(sat, moon, active, rows).sink { [weak self, weak container] in
            guard let self, let container else { return }
            container.coordinators.wakeOnLan.noteConnectionsUpdated(container.runtime.hub.connections)
            refreshConnectionsFacts(rt: container.runtime, conns: container.connections)
        }.store(in: &cancellables)
        rt.wifi.pairingAttempts.statePublisher.sink { [weak disc] attempts in disc?.followPairing(attempts) }.store(in: &cancellables)
        rt.hub.discoveredConnectionsPublisher.sink { [weak conns] list in
            if conns?.discoveredConnections != list {
                conns?.discoveredConnections = list
            }
        }.store(in: &cancellables)
        rt.wakePipeline.streamingCount.statePublisher.sink { [weak input = rt.input, weak disc] count in
            input?.setStreamingActive(count > 0)
            disc?.syncForegroundDiscovery()
        }.store(in: &cancellables)
        rt.wifi.localNetworkDeniedPublisher.sink { [weak disc] _ in disc?.syncForegroundDiscovery() }.store(in: &cancellables)
        rt.moonlight.localNetworkDeniedPublisher.sink { [weak disc] _ in disc?.syncForegroundDiscovery() }.store(in: &cancellables)
        Publishers.CombineLatest(rt.input.slotsPublisher, rt.hub.connectionsPublisher)
            .sink { [weak setup = container.coordinators.setup] pads, rows in setup?.followSetup(padIds: pads.map(\.id), rows: rows) }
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
        rt.diagnostics.useSlots { [weak ctrls = container.controllers] in ctrls?.slots ?? [] }
        rt.diagnostics.useAudio { [weak audio = rt.audio] slotId in audio?.padDiagnostics(slotId) }
        rt.diagnostics.useBackgroundInput { [weak input = rt.input] in input?.monitorsBackgroundEvents ?? false }
        rt.hub.connectionsPublisher.sink { [weak recorder = rt.recorder] rows in recorder?.observeLinks(rows) }.store(in: &cancellables)
        slotsSubject.sink { [weak recorder = rt.recorder] slots in recorder?.observeSlots(slots) }.store(in: &cancellables)
        rt.diagnostics.statePublisher.sink { [weak diag] snap in
            if diag?.snapshot != snap {
                diag?.snapshot = snap
                diag?.supportReportFacts.diagnostics = snap
            }
        }.store(in: &cancellables)
        rt.diagnosticsLog.statePublisher.sink { [weak diag] evs in
            if diag?.events != evs {
                diag?.events = evs
                diag?.supportReportFacts.diagnosticsEvents = evs
            }
        }.store(in: &cancellables)
        rt.inspector.statePublisher.sink { [weak diag] insp in
            if diag?.inspectorPageFacts.inspection != insp {
                diag?.inspectorPageFacts.inspection = insp
            }
        }.store(in: &cancellables)
        rt.reportPreparation.statePublisher.sink { [weak diag] prep in
            if diag?.supportReportFacts.reportPreparation != prep {
                diag?.supportReportFacts.reportPreparation = prep
            }
        }.store(in: &cancellables)
        observeControllerDbAndBench(container: container)
    }

    private func observeControllerDbAndBench(container: AppContainer) {
        let rt = container.runtime
        let diag = container.diagnostics
        let fallbackIndex = rt.controllerDb.index.state
        rt.diagnostics.useControllerData(
            index: { [weak db = rt.controllerDb] in db?.index.state ?? fallbackIndex },
            status: { [weak db = rt.controllerDb] in db?.state ?? ControllerDbStatus() }
        )
        rt.controllerDb.index.statePublisher.sink { [weak paths = rt.input.paths] index in
            paths?.useControllerIndex(index)
        }.store(in: &cancellables)
        rt.controllerDb.statePublisher.sink { [weak diag, weak settings = container.settings] status in
            if diag?.controllerDbFacts != status {
                diag?.controllerDbFacts = status
                diag?.supportReportFacts.controllerDb = status
                settings?.pageFacts.controllerDb = status
            }
        }.store(in: &cancellables)
        rt.outcomes.statePublisher.sink { [weak diag] out in
            if diag?.inspectorPageFacts.outcomes != out {
                diag?.inspectorPageFacts.outcomes = out
            }
        }.store(in: &cancellables)
        rt.bench.statePublisher.sink { [weak diag] runs in
            if diag?.inspectorPageFacts.benchRuns != runs {
                diag?.inspectorPageFacts.benchRuns = runs
            }
        }.store(in: &cancellables)
    }

    private func observeInputPaths(container: AppContainer) {
        let rt = container.runtime
        let diag = container.diagnostics
        let binding = container.coordinators.binding
        let slotComp = container.coordinators.slotComposition
        let paths = rt.input.paths
        paths.onTwinSlotMigrated = { [weak slotComp] old, new, identity in
            slotComp?.handleTwinSlotMigrated(from: old, to: new, identity: identity)
        }
        paths.statePublisher.sink { [weak slotComp, weak diag] facts in
            slotComp?.applyInputPathFacts(facts)
            if diag?.inspectorPageFacts.inputPaths != facts {
                diag?.inspectorPageFacts.inputPaths = facts
            }
        }.store(in: &cancellables)
        paths.offers.statePublisher.sink { [weak ctrls = container.controllers, weak binding] offers in
            ctrls?.gridFacts.directOffers = offers
            binding?.syncBindingPageFacts()
        }.store(in: &cancellables)
        paths.records.sink { [weak diagCoord = container.coordinators.diagnostics] record in
            diagCoord?.recordInputPath(record)
        }.store(in: &cancellables)
        paths.buttonCheck.statePublisher.sink { [weak diag] facts in diag?.buttonCheckFacts = facts }.store(in: &cancellables)
        paths.support.statePublisher.sink { [weak diag] facts in diag?.supportCaptureFacts = facts }.store(in: &cancellables)
        rt.input.slotsPublisher.sink { [weak paths] slots in paths?.slotsChanged(slots.map(\.id)) }.store(in: &cancellables)
        let factsProvider: (String) -> SlotInputPath? = { [weak paths] in paths?.facts(forSlot: $0) }
        let tickPaths: () -> Void = { [weak paths] in paths?.sampleRawRatesNow() }
        rt.diagnostics.useInputPaths(factsProvider, tick: tickPaths)
        rt.telemetry.useTick(tickPaths)
    }

    func installLifecycle(_ lifecycle: LifecycleSignals, lifecycleCoordinator lc: AppLifecycleCoordinator) {
        lifecycle.willSleep.sink { [weak lc] in lc?.prepareForSleep() }.store(in: &cancellables)
        lifecycle.didWake.sink { [weak lc] in lc?.resumeAfterWake() }.store(in: &cancellables)
        lifecycle.willTerminate.sink { [weak lc] in lc?.prepareToQuit() }.store(in: &cancellables)
        lifecycle.didHide.sink { [weak lc] in lc?.setAppHidden(true) }.store(in: &cancellables)
        lifecycle.didUnhide.sink { [weak lc] in lc?.setAppHidden(false) }.store(in: &cancellables)
        lifecycle.didBecomeActive.sink { [weak lc] in lc?.handleDidBecomeActive() }.store(in: &cancellables)
        lifecycle.didResignActive.sink { [weak lc] in lc?.handleDidResignActive() }.store(in: &cancellables)
        lifecycle.didMiniaturize.sink { [weak lc] in lc?.setWindowMiniaturized(true) }.store(in: &cancellables)
        lifecycle.didDeminiaturize.sink { [weak lc] in lc?.setWindowMiniaturized(false) }.store(in: &cancellables)
        lifecycle.screensDidSleep.sink { [weak lc] in lc?.handleDisplaysDidSleep() }.store(in: &cancellables)
        lifecycle.screensDidWake.sink { [weak lc] in lc?.handleDisplaysDidWake() }.store(in: &cancellables)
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
        let padLeft = rt.input.slotsPublisher.filter { [weak binding] slots in
            let targetId = binding?.resolveCurrentSlotId(slotId) ?? slotId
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
