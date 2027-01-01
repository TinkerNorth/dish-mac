// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Combine
import DishCore
import DishKernel

/// Mutable callback hooks & last failure state grouped on `AppContainerObserverBridge`.
struct ObserverBridgeHandlers {
    var lastFailure: ConnectionFailure?
    var onHostForgotten: ((String) -> Void)?
    var onPlayWindowOpen: (() -> Void)?
    var onPlayWindowClose: (() -> Void)?
    var onRemoteClipboard: ((String, String) -> Void)?
    var lastDesired: [String: [MoonlightPadRequest]] = [:]
}

/// Reactive observer & event-bus adapter owned by `AppContainer` so all Layer-3
/// coordinators and thin UI stores stay strictly Combine-free and non-dual-observed.
@MainActor
final class AppContainerObserverBridge {

    let failures = PassthroughSubject<ConnectionFailure, Never>()
    let screenSoundEndedEvents = PassthroughSubject<SoundEndedMessage, Never>()
    let playAutoBoundEvents = PassthroughSubject<PlayAutoBindNotice, Never>()
    let castTargetGoneEvents = PassthroughSubject<CastTargetGoneNotice, Never>()
    let playOverlayToggleEvents = PassthroughSubject<Void, Never>()
    let playVirtualKeyboardToggleEvents = PassthroughSubject<Void, Never>()

    let slotsSubject = CurrentValueSubject<[ControllerSlot], Never>([])
    let windowVisibleSubject = CurrentValueSubject<Bool, Never>(false)
    let boundPreferencesSubject = CurrentValueSubject<[String: SlotPreferences], Never>([:])

    var handlers = ObserverBridgeHandlers()
    var cancellables = Set<AnyCancellable>()

    func liveHealthPublisher(runtime: EngineRuntime) -> AnyPublisher<LiveHealthSnapshot, Never> {
        Publishers.CombineLatest4(
            windowVisibleSubject,
            runtime.hub.connectionsPublisher,
            slotsSubject,
            runtime.updates.statePublisher
        )
        .map { LiveHealthSnapshot(windowVisible: $0, connections: $1, slots: $2, update: $3) }
        .removeDuplicates()
        .eraseToAnyPublisher()
    }

    func wireAll(container: AppContainer, lifecycle: LifecycleSignals) {
        let rt = container.runtime
        rt.wifi.deviceName = rt.prefs.device.state
        rt.gate.update(rt.prefs.settings.flags)
        wireCoordinatorCallbacks(container: container)
        observeSlotsAndRouting(container: container)
        observeMoonlight(container: container)
        observeScreenAndTelemetry(container: container)
        observePreferencesAndShell(container: container)
        observeDiagnosticsAndPaths(container: container)
        installLifecycle(lifecycle, lifecycleCoordinator: container.coordinators.lifecycle)
        rt.wakePipeline.start()
        rt.updates.start()
        rt.controllerDb.start()
        rt.audio.start()
        rt.screen.start()
        container.coordinators.library.hydrateOfflineLibraries()
        container.coordinators.lifecycle.refreshLoginItemStatus()
        if rt.store.onboarding.localNetworkPrimed {
            rt.wifi.autoReconnectAll()
        }
    }

    func reportFailure(_ failure: ConnectionFailure) {
        handlers.lastFailure = failure
        failures.send(failure)
    }

    private func wireCoordinatorCallbacks(container: AppContainer) {
        let coords = container.coordinators
        wirePlayAndWakeCallbacks(coords: coords)
        wireDiscoveryAndSetupCallbacks(container: container, coords: coords)
        wireBindingAndScreenBridge(container: container, runtime: container.runtime)
    }

    private func wirePlayAndWakeCallbacks(coords: DomainCoordinators) {
        let lc = coords.lifecycle
        coords.playInput.displaysAsleepProvider = { [weak lc] in lc?.flags.lifecycleState.displaysAsleep ?? false }
        coords.playInput.onOverlayToggle = { [weak self] in self?.playOverlayToggleEvents.send(()) }
        coords.playInput.onVirtualKeyboardToggle = { [weak self] in self?.playVirtualKeyboardToggleEvents.send(()) }
        coords.playInput.configureDesktopVirtualMouseCallbacks()
        coords.playSession.onPairConnection = { [weak d = coords.discovery] cid in
            d?.pairConnection(cid)
        }
        coords.playSession.onWakePcThenPlay = { [weak w = coords.wakeOnLan] cid, appId in
            w?.wakePc(connectionId: cid, thenPlayAppId: appId)
        }
        coords.playSession.onBindController = { [weak b = coords.binding] sid, cid in b?.bind(slotId: sid, connectionId: cid) }
        coords.playSession.onUnbindController = { [weak b = coords.binding] sid in b?.unbind(slotId: sid) }
        coords.playSession.onResolveSlotId = { [weak b = coords.binding] sid in b?.resolveCurrentSlotId(sid) ?? sid }
        coords.playSession.onAutoBindNotice = { [weak self] notice in self?.playAutoBoundEvents.send(notice) }
        coords.playSession.onWindowClosed = { [weak lc] in lc?.handlePlayWindowClosed() }
        coords.playSession.onWindowVisibilityChanged = { [weak lc] vis, min in
            lc?.setPlayWindowVisibility(visible: vis, miniaturized: min)
        }
        coords.playSession.onWindowOcclusionChanged = { [weak lc] occ in lc?.setPlayWindowOcclusion(occ) }
        coords.playSession.onDisplayMetricsUpdated = { [weak lc] metrics in lc?.updateDisplayMetrics(metrics) }
        coords.wakeOnLan.onReconnect = { [weak d = coords.discovery] cid in d?.reconnect(cid) }
        coords.wakeOnLan.onLaunchPlayAppNow = { [weak p = coords.playSession] cid, appId in
            p?.launchPlayAppNow(connectionId: cid, appId: appId)
        }
    }

    private func wireDiscoveryAndSetupCallbacks(container: AppContainer, coords: DomainCoordinators) {
        coords.discovery.lifecycleFlagsProvider = { [weak lc = coords.lifecycle] in
            let flags = lc?.flags ?? AppLifecycleFlags()
            return (flags.foregroundWindowVisible, flags.windowMiniaturized, flags.systemAsleep, flags.appHidden)
        }
        coords.discovery.onReportFailure = { [weak self] failure in self?.reportFailure(failure) }
        coords.discovery.onDismissCustomConnection = { [weak c = coords.customConnection] in c?.dismissCustomConnection() }
        coords.discovery.onClearForgottenHost = { [weak self, weak container] id in
            container?.coordinators.binding.clearForgottenBinding(id)
            container?.coordinators.library.clearHost(id)
            container?.coordinators.playSession.clearHost(id)
            container?.coordinators.streamSettings.clearHost(id)
            self?.handlers.onHostForgotten?(id)
        }
        coords.customConnection.onMigrateHost = { [weak container] oldId, newId in
            container?.coordinators.library.migrateHost(from: oldId, to: newId)
            container?.coordinators.playSession.migrateHost(from: oldId, to: newId)
            container?.coordinators.streamSettings.migrateHost(from: oldId, to: newId)
        }
        coords.setup.onCurrentChoice = { [weak b = coords.binding] sid in b?.currentChoice(sid) ?? BindingChoice() }
        coords.setup.onAdoptBindingDraft = { [weak b = coords.binding] draft in b?.adoptBindingDraft(draft) }
        coords.setup.onCloseBindingDraft = { [weak b = coords.binding] force in b?.closeBindingDraft(force: force) }
        coords.setup.onApplyBinding = { [weak b = coords.binding] draft in b?.applyBinding(draft) }
        coords.setup.onScanIfPrimed = { [weak d = coords.discovery] in d?.scanIfPrimed() }
        coords.setup.onEndPairingOnLeave = { [weak d = coords.discovery] in
            d?.leftConnections()
            d?.cancelActiveMoonlightPin()
        }
        coords.setup.onUpdateSetupSurfaces = { [weak d = coords.discovery] step in d?.updateSetupDiscoverySurface(step) }
        coords.lifecycle.onWindowVisibleChanged = { [weak self] vis in self?.windowVisibleSubject.send(vis) }
    }

    private func wireBindingAndScreenBridge(container: AppContainer, runtime rt: EngineRuntime) {
        let coords = container.coordinators
        coords.binding.hooks.onBoundPreferencesChanged = { [weak self] prefs in self?.boundPreferencesSubject.send(prefs) }
        coords.binding.hooks.onSlotsChanged = { [weak self] slots in self?.slotsSubject.send(slots) }
        coords.binding.hooks.onRefreshOfflineSlots = { [weak sc = coords.slotComposition] in sc?.refreshOfflineSlots() }
        coords.binding.hooks.onReconnect = { [weak d = coords.discovery] cid in d?.reconnect(cid) }
        coords.binding.hooks.onPairConnection = { [weak d = coords.discovery] cid in d?.pairConnection(cid) }
        coords.binding.hooks.onSetupActive = { [weak s = coords.setup] in s?.setupState != nil }
        coords.binding.hooks.onSetupApplied = { [weak s = coords.setup] in s?.markSetupApplied() }
        coords.binding.hooks.onSetupRestartSeed = { [weak s = coords.setup] sid in s?.startSetup(seed: sid) }
        coords.binding.hooks.onSetupMigrateDraft = { [weak s = coords.setup] old, new in s?.migrateOpenDraft(from: old, to: new) }
        coords.binding.hooks.onStopApplyWatch = { [weak watch = rt.bindingWatch] in watch?.end() }
        coords.binding.hooks.onStartApplyWatch = { [weak self, weak container] slotId, connectionId, onEvent in
            guard let self, let container else { return }
            let sources = applySources(slotId: slotId, connectionId: connectionId, container: container)
            container.runtime.bindingWatch.begin(sources: sources, onEvent: onEvent)
        }
        wireScreenBridge(container: container, runtime: rt)
    }

    private func wireScreenBridge(container: AppContainer, runtime rt: EngineRuntime) {
        let coords = container.coordinators
        rt.screenBridge.onMoonlightStopRequested = { [weak moon = rt.moonlight] hostId in
            moon?.stopScreenStream(hostId: hostId)
        }
        rt.screenBridge.onMoonlightLocalMuteChanged = { [weak moon = rt.moonlight] hostId, muted in
            moon?.connections[hostId]?.mediaSession?.setMuted(muted)
        }
        rt.screenBridge.globalStreamSettingsProvider = { [weak global = rt.prefs.globalStream] in
            global?.state ?? StreamQuickSettings()
        }
        rt.screenBridge.hostCapabilityGateProvider = { [weak s = coords.streamSettings] id in
            s?.hostCapabilityGate(for: id) ?? .unrestricted
        }
        rt.screenBridge.onMoonlightReconfigureRequested = { [weak p = coords.playSession] hostId, settings in
            await p?.reconfigureMoonlightStream(hostId: hostId, settings: settings) ?? false
        }
        rt.screenBridge.moonlightTelemetryProvider = { [weak moon = rt.moonlight, weak mailbox = rt.screen.frameMailbox] hostId in
            guard let conn = moon?.connections[hostId], let media = conn.mediaSession else { return nil }
            let summary = media.telemetrySnapshot(rttMs: conn.controlRoundTripMs.map(Double.init))
            let perStage = media.perStageTelemetrySnapshot(renderUs: mailbox?.lastRenderUs ?? 0)
            return (summary, perStage)
        }
        rt.screenBridge.onScreenStateUpdated = { [weak store = container.playSession] screen in store?.sync(from: screen) }
        rt.screenBridge.onEvent = { [weak self, weak container] event in self?.handleScreenUiEvent(event, container: container) }
    }

    private func handleScreenUiEvent(_ event: ScreenUiEvent, container: AppContainer?) {
        switch event {
        case .openPlayWindow:
            handlers.onPlayWindowOpen?()
            container?.coordinators.lifecycle.notePlayWindowOpened()
        case .closePlayWindow:
            container?.coordinators.lifecycle.notePlayWindowClosed()
            handlers.onPlayWindowClose?()
        case .playSessionModeChanged:
            container?.coordinators.playInput.syncPlayPadChordMode()
        case let .soundEndedToast(message):
            screenSoundEndedEvents.send(message)
        case let .castTargetGone(notice):
            castTargetGoneEvents.send(notice)
        case let .remoteClipboardReceived(connectionId, text):
            handlers.onRemoteClipboard?(connectionId, text)
        case .sessionCreated:
            break
        }
    }
}
