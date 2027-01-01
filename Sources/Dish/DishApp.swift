// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import AppIntents
import AppKit
import DishCore
import DishCrashUpload
import DishEngine
import DishTokens
import SwiftUI

@main
struct DishApp: App {

    private let container: AppContainer
    @State private var notifications: DishNotificationCenter
    @State private var editMenu = EditMenuState()
    @State private var playWindow: PlayWindowController
    private let failureNotifier = FailureNotifier()
    private let moonlightNotifier = MoonlightNotifier()
    private let updateNotifier = UpdateNotifier()
    private let lidNotifier = LidNotifier()
    private let padNotifier = PadNotifier()
    private let playNotifier = PlayNotifier()
    private let systemNotifications = SystemNotificationService()
    private let dockBadge = DockBadgeController()
    private let swipeBack = SwipeBackMonitor()
    private let displayMetricsMonitor = DisplayMetricsMonitor()
    private let deepLinkHydration = DeepLinkHydrationBox()
    private let artworkCache = AppArtworkCache.live()
    private let intentContext: DishIntentContext
    @State private var navigation: NavigationStore
    @NSApplicationDelegateAdaptor private var delegate: DishAppDelegate
    @Environment(\.openWindow) private var openWindow
    private let licenseNotice = LazyThirdPartyNotice(bundle: L10n.app.catalog.bundle)

    init() {
        CrashHandler.install(log: CrashLog.standard())
        NSApplication.shared.setActivationPolicy(.regular)
        NSApplication.shared.activate(ignoringOtherApps: true)
        let appContainer = AppContainer(
            lifecycle: appKitLifecycleSignals(workspace: NSWorkspace.shared.notificationCenter),
            appVersion: bundleVersion(Bundle.main),
            crashLog: CrashLog.standard(),
            crashUploader: SentryCrashUploader(dsn: crashReportingAddress(Bundle.main), appVersion: bundleVersion(Bundle.main)),
            loginItem: SMAppServiceLoginItemGateway(),
            nowPlaying: SystemScreenNowPlayingGateway()
        )
        let navStore = NavigationStore(
            preferences: UiPreferenceStore(defaults: .standard),
            onboarding: OnboardingPreferenceStore(defaults: .standard),
            activateWindow: activateDish
        )
        let context = DishIntentContext(container: appContainer) { request in
            navStore.send(.external(request))
        }
        container = appContainer
        _notifications = State(initialValue: DishNotificationCenter(ticker: appContainer.ticker))
        _playWindow = State(initialValue: PlayWindowController(ticker: appContainer.ticker))
        _navigation = State(initialValue: navStore)
        intentContext = context
        AppDependencyManager.shared.add(dependency: context)
    }

    private var dishTextSize: DishTextSize {
        container.settings.preferences.textSize == .large ? .large : .default
    }

    private var menuBarInserted: Binding<Bool> {
        Binding(
            get: { container.settings.preferences.showInMenuBar },
            set: { container.settings.setShowInMenuBar($0) }
        )
    }

    var body: some Scene {
        let initialSize = launchWindowSize(availableScreenHeight: availableScreenHeight())
        let playSize = playWindowDefaultSize(availableFrame: availableScreenVisibleFrame())
        Window(L10n.app.appName, id: DishWindow.main) {
            ShellView(loadLicenseNotice: licenseNotice.read)
                .preferredColorScheme(colorScheme(for: container.settings.preferences.theme))
                .environment(\.dishTextSize, dishTextSize)
                .environment(\.dishAnimationsPaused, container.settings.uiAnimationsPaused)
                .dishStores(container)
                .environment(navigation)
                .environment(notifications)
                .environment(\.pasteboard, .system)
                .environment(\.diagnosticsMailer, .system)
                .environment(\.openLoginItems, .system)
                .environment(\.appArtworkLoader, makeArtworkLoader())
                .frame(minWidth: DishSize.windowMinWidth, minHeight: DishSize.windowMinHeight)
                .background(DishTheme.background.ignoresSafeArea())
                .background(WindowFrameRestorer())
                .onAppear(perform: bindNotifiers)
                .onOpenURL(perform: handleDeepLink)
        }
        .windowResizability(.contentMinSize)
        .defaultSize(width: initialSize.width, height: initialSize.height)
        .commands {
            ShellCommands(
                playSession: container.playSession,
                connections: container.connections,
                settings: container.settings,
                navigation: navigation,
                notifications: notifications,
                editMenu: editMenu,
                show: show,
                openCustom: openCustomConnection,
                playWindow: playWindow
            )
        }

        Window(L10n.app.play, id: DishWindow.play) {
            PlayWindowView(
                controller: playWindow,
                onOpenAppLibrary: { cid in
                    openWindow(id: DishWindow.main)
                    navigation.send(.openAppLibrary(connectionId: cid))
                    activateDish()
                },
                onShowConnectionCheck: { cid in show(.showPage(.pcDetail(connectionId: cid))) }
            )
            .preferredColorScheme(.dark)
            .environment(\.dishTextSize, dishTextSize)
            .environment(\.dishAnimationsPaused, container.settings.uiAnimationsPaused)
            .dishStores(container)
            .environment(notifications)
            .frame(minWidth: DishSize.playWindowMinWidth, minHeight: DishSize.playWindowMinHeight)
        }
        .windowResizability(.contentMinSize)
        .defaultSize(width: playSize.width, height: playSize.height)

        MenuBarExtra(isInserted: menuBarInserted) {
            MenuBarMenu(show: show)
                .dishStores(container)
        } label: {
            MenuBarIconLabel()
                .dishStores(container)
        }
    }

    private func bindNotifiers() {
        failureNotifier.bind(failures: container.failures.eraseToAnyPublisher(), center: notifications, open: openInWorkspace)
        moonlightNotifier.bind(events: container.moonlight.events.eraseToAnyPublisher(), center: notifications, quitApp: quitMoonlightApp)
        updateNotifier.bind(checker: container.updates, center: notifications)
        lidNotifier.bind(lidPausedStreaming: container.lidPausedStreaming, center: notifications)
        padNotifier.bind(keepsDisconnecting: container.padKeepsDisconnecting, center: notifications)
        bindPlayNotifiersAndCallbacks()
        dockBadge.bind(health: container.liveHealthPublisher)
        bindSystemNotifications()
        bindSwipeBack()
        editMenu.install()
        intentContext.updateShow(show)
        bindDelegate()
    }

    private func bindPlayNotifiersAndCallbacks() {
        playNotifier.bind(
            soundEnded: container.screenSoundEndedEvents.eraseToAnyPublisher(),
            autoBound: container.playAutoBoundEvents.eraseToAnyPublisher(),
            undoAutoBind: { [weak container] slotIds in container?.undoAutoBind(slotIds: slotIds) },
            center: notifications
        )
        playNotifier.bindPlayEvents(
            castTargetGone: container.castTargetGoneEvents.eraseToAnyPublisher(),
            overlayToggle: container.playOverlayToggleEvents.eraseToAnyPublisher(),
            onToggleOverlay: { [weak playWindow] in playWindow?.toggleOverlay() },
            virtualKeyboardToggle: container.playVirtualKeyboardToggleEvents.eraseToAnyPublisher(),
            onToggleVirtualKeyboard: { [weak playWindow] in playWindow?.requestToggleVirtualKeyboardPopover() },
            center: notifications
        )
        container.onHostForgotten = { [artworkCache] id in
            Task { await artworkCache.evictHost(connectionId: id) }
        }
        container.setScreenNowPlayingTitle { L10n.app.pcSound }
        container.setScreenDisplayMetricsProvider { [weak playWindow] in
            currentDisplayMetrics(for: playWindow?.window)
        }
        displayMetricsMonitor.install { [weak container, weak playWindow] in
            container?.updateDisplayMetrics(currentDisplayMetrics(for: playWindow?.window))
        }
        container.setRemoteClipboardHandler { _, text in
            PlayClipboardBridge.writeRemoteText(text)
        }
        playWindow.onInteractionBlockedChanged = { [weak container] blocked in
            container?.setPlayOverlayInteractionBlocked(blocked)
        }
        container.setPlayWindowCallbacks(
            open: {
                openWindow(id: DishWindow.play)
                playWindow.raiseWindow()
            },
            close: {
                playWindow.programmaticallyClose()
            }
        )
    }
}

private extension DishApp {

    func bindSystemNotifications() {
        systemNotifications.bind(
            health: container.liveHealthPublisher,
            handlers: SystemNotificationService.Handlers(
                showHome: { show(.showDestination(.home)) },
                showPc: { id in show(.showPage(.pcDetail(connectionId: id))) },
                reconnectPc: { [weak container] id in container?.connections.reconnect(id) },
                stopStreaming: { [weak container] in container?.stopAllStreaming() },
                showSettings: { show(.showDestination(.settings)) }
            )
        )
    }

    func bindSwipeBack() {
        swipeBack.install(
            canGoBack: { [weak container, weak navigation] in
                guard let container, let navigation else { return false }
                let pairing = container.connections.pairing
                let hasOverlay = (pairing.openPairing != nil && pairing.pairingOverlayVisible)
                    || (pairing.moonlightPin != nil && pairing.moonlightPinOverlayVisible)
                    || container.playSession.overlay.activeJoinPrompt != nil
                return canSwipeBack(
                    navigation: navigation.state,
                    customConnectionPresented: pairing.customConnectionSheet.isPresented,
                    applyProgress: container.controllers.bindingFacts.progress,
                    hasBlockingOverlay: hasOverlay
                )
            },
            onBack: { [weak container, weak navigation] in
                guard let navigation else { return }
                if case .setup = navigation.state.path.last, container?.connections.trySetupStepBack() == true {
                    return
                }
                navigation.send(.pop)
            }
        )
    }

    func bindDelegate() {
        delegate.bind(
            background: container.background,
            announcer: systemNotifications,
            lifecycle: DishAppDelegate.LifecycleHooks(
                liveStreamNames: { [weak container] in liveStreamingPcNames(container) },
                holdsActivePlayOrSound: { [weak container] in container?.holdsActivePlayOrSound ?? false },
                needsScreenQuitFlush: { [weak container] in container?.hasActiveScreenToFlushOnQuit ?? false },
                flushScreenOnQuit: { [weak container] in await container?.flushScreenStopForQuit() },
                stopStreaming: { [weak container] in container?.stopAllStreaming() },
                reopenMainWindow: {
                    openWindow(id: DishWindow.main)
                    activateDish()
                }
            ),
            dockState: { [weak container] in
                guard let container else { return dockMenuState(connections: [], slots: [], canScan: false) }
                return dockMenuState(
                    connections: container.connections.connections,
                    slots: container.controllers.slots,
                    mic: container.controllers.micIndicator,
                    isScanning: container.connections.isScanning,
                    canScan: container.connections.canScanLocalNetwork,
                    soundAlone: container.playSession.menuBarSound
                )
            },
            dockActions: DockMenuController.Actions(
                reconnectPc: { [weak container] id in container?.connections.reconnect(id) },
                stopStreaming: { [weak container] in container?.stopAllStreaming() },
                stopSoundAlone: { [weak container] id in container?.playSession.setSoundOff(connectionId: id) },
                toggleMic: { [weak container] in container?.controllers.toggleAllMics() },
                showDish: { show(.showDestination(.home)) },
                scanAgain: { [weak container] in _ = container?.connections.scanIfPermitted() }
            )
        )
    }

    func handleDeepLink(_ url: URL) {
        guard let action = routeDeepLink(url) else { return }
        deepLinkHydration.cancel()
        switch action {
        case let .navigate(request):
            if let targetSlotId = deepLinkTargetSlotId(request), container.controllers.slots.isEmpty {
                let appContainer = container
                let task = Task { @MainActor in
                    await awaitSlotHydrationIfNeeded(
                        targetSlotId: targetSlotId,
                        currentSlots: { appContainer.controllers.slots },
                        slotsPublisher: appContainer.slotsPublisher
                    )
                    guard !Task.isCancelled else { return }
                    finishDeepLinkNavigation(request)
                }
                deepLinkHydration.replace(task)
            } else {
                finishDeepLinkNavigation(request)
            }
        case .scan:
            show(.showDestination(.connections))
            _ = container.connections.scanIfPermitted()
        case let .customConnection(proto, address, udpPort):
            openWindow(id: DishWindow.main)
            activateDish()
            container.connections.openCustomConnection(proto: proto, initialAddress: address, initialUdpPort: udpPort)
        }
    }

    func finishDeepLinkNavigation(_ request: ExternalRequest) {
        let slotIds = Set((container.controllers.slots + container.controllers.offlineSlots).map(\.id))
        let connectionIds = Set((container.connections.connections + container.connections.discoveredConnections).map(\.id))
        let resolved = resolveDeepLinkRequest(request, knownSlotIds: slotIds, knownConnectionIds: connectionIds)
        show(resolved.request)
        if let notice = resolved.notice {
            let words = L10n.app
            let title = switch notice {
            case .controllerNotFound: words.controllerNotFoundNotice
            case .pcNotFound: words.pcNotFoundNotice
            }
            notifications.info(title: title, key: "deeplink.notFound")
        }
    }

    func quitMoonlightApp(_ host: MoonlightHost) {
        container.quitMoonlightApp(host.id)
    }

    func show(_ request: ExternalRequest) {
        openWindow(id: DishWindow.main)
        navigation.send(.external(request))
    }

    func makeArtworkLoader() -> AppArtworkLoader {
        let cache = artworkCache
        let appContainer = container
        return AppArtworkLoader { request in
            await cache.image(for: request) { ifNoneMatch in
                await appContainer.fetchAppArt(
                    connectionId: request.connectionId,
                    appId: request.appId,
                    variant: request.variant,
                    ifNoneMatch: ifNoneMatch
                )
            }
        }
    }

    func openCustomConnection() {
        openWindow(id: DishWindow.main)
        activateDish()
        container.connections.openCustomConnection()
    }
}

@MainActor
private func liveStreamingPcNames(_ container: AppContainer?) -> [String] {
    guard let container else { return [] }
    let liveIds = Set(container.controllers.slots.compactMap(\.boundConnectionId))
    return container.connections.connections
        .filter { liveIds.contains($0.id) && ($0.live == .connected || $0.live == .unstable) }
        .map { connectionTitle($0) }
}

@MainActor
func openInWorkspace(_ url: URL) {
    NSWorkspace.shared.open(url)
}

@MainActor
func activateDish() {
    NSApplication.shared.activate(ignoringOtherApps: true)
}

enum DishWindow {
    static let main = "main"
    static let play = "play"
}

func launchWindowHeight(availableScreenHeight: CGFloat?) -> CGFloat {
    guard let availableScreenHeight, availableScreenHeight > 0 else {
        return DishSize.windowDefaultHeight
    }
    return max(DishSize.windowMinHeight, min(DishSize.windowDefaultHeight, availableScreenHeight - DishSpace.page))
}

func launchWindowSize(availableScreenHeight: CGFloat?) -> CGSize {
    CGSize(width: DishSize.windowDefaultWidth, height: launchWindowHeight(availableScreenHeight: availableScreenHeight))
}

@MainActor
private func availableScreenHeight() -> CGFloat? {
    availableScreenVisibleFrame()?.height
}

@MainActor
private func availableScreenVisibleFrame() -> CGRect? {
    (NSScreen.main ?? NSScreen.screens.first)?.visibleFrame
}

func crashReportingAddress(_ bundle: Bundle) -> String? {
    bundle.object(forInfoDictionaryKey: "DishSentryDSN") as? String
}

func bundleVersion(_ bundle: Bundle) -> String {
    let short = bundle.infoDictionary?["CFBundleShortVersionString"] as? String ?? ""
    return isValidVersion(short) ? short : "0.0.0"
}
