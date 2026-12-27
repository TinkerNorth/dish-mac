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

    @State private var model: AppModel
    @State private var notifications = DishNotificationCenter()
    @State private var editMenu = EditMenuState()
    @State private var playWindow = PlayWindowController()
    private let failureNotifier = FailureNotifier()
    private let moonlightNotifier = MoonlightNotifier()
    private let updateNotifier = UpdateNotifier()
    private let lidNotifier = LidNotifier()
    private let padNotifier = PadNotifier()
    private let playNotifier = PlayNotifier()
    private let systemNotifications = SystemNotificationService()
    private let dockBadge = DockBadgeController()
    private let swipeBack = SwipeBackMonitor()
    private let deepLinkHydration = DeepLinkHydrationBox()
    private let artworkCache = AppArtworkCache()
    private let intentContext: DishIntentContext
    @State private var navigation: NavigationStore
    @NSApplicationDelegateAdaptor private var delegate: DishAppDelegate
    @Environment(\.openWindow) private var openWindow
    private let licenseNotice = LazyThirdPartyNotice(bundle: L10n.app.catalog.bundle)

    init() {
        // First, so a fault anywhere after this leaves a backtrace the user
        // can review and choose to send; nothing is transmitted.
        CrashHandler.install(log: CrashLog.standard())
        // `swift run` launches a bare binary with no .app bundle, so the
        // activation policy is set here for the window and the Dock icon.
        NSApplication.shared.setActivationPolicy(.regular)
        NSApplication.shared.activate(ignoringOtherApps: true)
        let appModel = AppModel(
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
        let context = DishIntentContext(model: appModel) { request in
            navStore.send(.external(request))
        }
        _model = State(initialValue: appModel)
        _navigation = State(initialValue: navStore)
        intentContext = context
        AppDependencyManager.shared.add(dependency: context)
    }

    private var dishTextSize: DishTextSize {
        model.preferenceFacts.textSize == .large ? .large : .default
    }

    private var menuBarInserted: Binding<Bool> {
        Binding(
            get: { model.preferenceFacts.showInMenuBar },
            set: { model.setShowInMenuBar($0) }
        )
    }

    var body: some Scene {
        let initialSize = launchWindowSize(availableScreenHeight: availableScreenHeight())
        let playSize = playWindowDefaultSize(availableFrame: availableScreenVisibleFrame())
        Window(L10n.app.appName, id: DishWindow.main) {
            ShellView(loadLicenseNotice: licenseNotice.read)
                .preferredColorScheme(colorScheme(for: model.preferenceFacts.theme))
                .environment(\.dishTextSize, dishTextSize)
                .environment(\.dishAnimationsPaused, model.uiAnimationsPaused)
                .environment(model)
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
                model: model,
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
                onOpenAppLibrary: { cid in show(.showPage(.appLibrary(connectionId: cid))) }
            )
            .preferredColorScheme(.dark)
            .environment(\.dishTextSize, dishTextSize)
            .environment(\.dishAnimationsPaused, model.uiAnimationsPaused)
            .environment(model)
            .environment(notifications)
            .frame(minWidth: DishSize.playWindowMinWidth, minHeight: DishSize.playWindowMinHeight)
        }
        .windowResizability(.contentMinSize)
        .defaultSize(width: playSize.width, height: playSize.height)

        MenuBarExtra(isInserted: menuBarInserted) {
            MenuBarMenu(show: show)
                .environment(model)
        } label: {
            MenuBarIconLabel()
                .environment(model)
        }
    }

    private func bindNotifiers() {
        failureNotifier.bind(failures: model.failures.eraseToAnyPublisher(), center: notifications, open: openInWorkspace)
        moonlightNotifier.bind(events: model.moonlight.events.eraseToAnyPublisher(), center: notifications, quitApp: quitMoonlightApp)
        updateNotifier.bind(checker: model.updates, center: notifications)
        lidNotifier.bind(lidPausedStreaming: model.lidPausedStreaming, center: notifications)
        padNotifier.bind(keepsDisconnecting: model.padKeepsDisconnecting, center: notifications)
        playNotifier.bind(
            soundEnded: model.screenSoundEndedEvents.eraseToAnyPublisher(),
            autoBound: model.playAutoBoundEvents.eraseToAnyPublisher(),
            undoAutoBind: { [weak model] slotIds in model?.undoAutoBind(slotIds: slotIds) },
            center: notifications
        )
        model.setScreenNowPlayingTitle { L10n.app.pcSound }
        model.setScreenDisplayMetricsProvider { [weak playWindow] in
            currentDisplayMetrics(for: playWindow?.window)
        }
        model.updateDisplayMetrics(currentDisplayMetrics(for: playWindow.window))
        NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak model, weak playWindow] _ in
            Task { @MainActor in
                model?.updateDisplayMetrics(currentDisplayMetrics(for: playWindow?.window))
            }
        }
        model.setRemoteClipboardHandler { _, text in
            PlayClipboardBridge.writeRemoteText(text)
        }
        model.setPlayWindowCallbacks(
            open: {
                openWindow(id: DishWindow.play)
                playWindow.raiseWindow()
            },
            close: {
                playWindow.programmaticallyClose()
            }
        )
        dockBadge.bind(health: model.liveHealthPublisher)
        bindSystemNotifications()
        bindSwipeBack()
        editMenu.install()
        intentContext.updateShow(show)
        bindDelegate()
    }

    private func bindSystemNotifications() {
        systemNotifications.bind(
            health: model.liveHealthPublisher,
            handlers: SystemNotificationService.Handlers(
                showHome: { show(.showDestination(.home)) },
                showPc: { id in show(.showPage(.pcDetail(connectionId: id))) },
                reconnectPc: { [weak model] id in model?.reconnect(id) },
                stopStreaming: { [weak model] in model?.stopAllStreaming() },
                showSettings: { show(.showDestination(.settings)) }
            )
        )
    }

    private func bindSwipeBack() {
        swipeBack.install(
            canGoBack: { [weak model, weak navigation] in
                guard let model, let navigation else { return false }
                return canSwipeBack(
                    navigation: navigation.state,
                    customConnectionPresented: model.customConnectionSheet.isPresented,
                    applyProgress: model.bindingFacts.progress
                )
            },
            onBack: { [weak navigation] in
                navigation?.send(.pop)
            }
        )
    }

    private func bindDelegate() {
        delegate.bind(
            background: model.background,
            announcer: systemNotifications,
            lifecycle: DishAppDelegate.LifecycleHooks(
                liveStreamNames: { [weak model] in liveStreamingPcNames(model) },
                holdsActivePlayOrSound: { [weak model] in model?.holdsActivePlayOrSound ?? false },
                needsScreenQuitFlush: { [weak model] in model?.hasActiveScreenToFlushOnQuit ?? false },
                flushScreenOnQuit: { [weak model] in await model?.flushScreenStopForQuit() },
                stopStreaming: { [weak model] in model?.stopAllStreaming() },
                reopenMainWindow: {
                    openWindow(id: DishWindow.main)
                    activateDish()
                }
            ),
            dockState: { [weak model] in
                guard let model else { return dockMenuState(connections: [], slots: [], canScan: false) }
                return dockMenuState(
                    connections: model.connections,
                    slots: model.slots,
                    mic: model.micIndicator,
                    isScanning: model.isScanningConnections,
                    canScan: model.canScanLocalNetwork,
                    soundAlone: model.menuBarSoundFacts
                )
            },
            dockActions: DockMenuController.Actions(
                reconnectPc: { [weak model] id in model?.reconnect(id) },
                stopStreaming: { [weak model] in model?.stopAllStreaming() },
                stopSoundAlone: { [weak model] id in model?.setScreenSoundOff(connectionId: id) },
                toggleMic: { [weak model] in model?.toggleAllMics() },
                showDish: { show(.showDestination(.home)) },
                scanAgain: { [weak model] in _ = model?.scanIfPermitted() }
            )
        )
    }

    private func handleDeepLink(_ url: URL) {
        guard let action = routeDeepLink(url) else { return }
        deepLinkHydration.cancel()
        switch action {
        case let .navigate(request):
            if let targetSlotId = deepLinkTargetSlotId(request), model.slots.isEmpty {
                let model = model
                let task = Task { @MainActor in
                    await awaitSlotHydrationIfNeeded(
                        targetSlotId: targetSlotId,
                        currentSlots: { model.slots },
                        slotsPublisher: model.slotsPublisher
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
            _ = model.scanIfPermitted()
        case let .customConnection(proto, address, udpPort):
            openWindow(id: DishWindow.main)
            activateDish()
            model.openCustomConnection(proto: proto, initialAddress: address, initialUdpPort: udpPort)
        }
    }

    private func finishDeepLinkNavigation(_ request: ExternalRequest) {
        let slotIds = Set((model.slots + model.offlineSlots).map(\.id))
        let connectionIds = Set((model.connections + model.discoveredConnections).map(\.id))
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

    private func quitMoonlightApp(_ host: MoonlightHost) {
        model.quitMoonlightApp(host.id)
    }

    /// The window comes up, closed or not, on what was asked for.
    private func show(_ request: ExternalRequest) {
        openWindow(id: DishWindow.main)
        navigation.send(.external(request))
    }

    private func makeArtworkLoader() -> AppArtworkLoader {
        let cache = artworkCache
        let appModel = model
        return AppArtworkLoader { request in
            await cache.image(for: request) { ifNoneMatch in
                await appModel.fetchAppArt(
                    connectionId: request.connectionId,
                    appId: request.appId,
                    variant: request.variant,
                    ifNoneMatch: ifNoneMatch
                )
            }
        }
    }

    private func openCustomConnection() {
        openWindow(id: DishWindow.main)
        activateDish()
        model.openCustomConnection()
    }
}

@MainActor
private func liveStreamingPcNames(_ model: AppModel?) -> [String] {
    guard let model else { return [] }
    let liveIds = Set(model.slots.compactMap(\.boundConnectionId))
    return model.connections
        .filter { liveIds.contains($0.id) && ($0.live == .connected || $0.live == .unstable) }
        .map { connectionTitle($0) }
}

/// Opens a link or a System Settings pane, for a toast's button.
@MainActor
func openInWorkspace(_ url: URL) {
    NSWorkspace.shared.open(url)
}

/// Brings Dish forward, for a request from outside the window.
@MainActor
func activateDish() {
    NSApplication.shared.activate(ignoringOtherApps: true)
}

/// The scene ids Dish opens.
enum DishWindow {
    static let main = "main"
    static let play = "play"
}

/// Default launch window height (D-80 Law 5): `min(660, availableScreenHeight - 24)`,
/// floored at `windowMinHeight` (`560`) so the launch frame never goes below the minimum floor.
func launchWindowHeight(availableScreenHeight: CGFloat?) -> CGFloat {
    guard let availableScreenHeight, availableScreenHeight > 0 else {
        return DishSize.windowDefaultHeight
    }
    return max(DishSize.windowMinHeight, min(DishSize.windowDefaultHeight, availableScreenHeight - DishSpace.page))
}

/// Default launch window size (D-80 Law 5): `1040 × launchWindowHeight(availableScreenHeight:)`.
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

/// The crash-reporting address `bundle.sh` wrote into the plist from the
/// release secret; nil for a bare `swift run` binary, a pull request or a
/// fork, which can then send nothing.
func crashReportingAddress(_ bundle: Bundle) -> String? {
    bundle.object(forInfoDictionaryKey: "DishSentryDSN") as? String
}

/// The running build as the bundle reports it; a bare `swift run` binary has
/// no plist and reads as the zero version, which no manifest can be older than.
func bundleVersion(_ bundle: Bundle) -> String {
    let short = bundle.infoDictionary?["CFBundleShortVersionString"] as? String ?? ""
    return isValidVersion(short) ? short : "0.0.0"
}

/// The close-to-background, Dock menu/reopen, and live-Quit confirmation rules at the AppKit seam (D-71).
@MainActor
final class DishAppDelegate: NSObject, NSApplicationDelegate {
    struct LifecycleHooks {
        var liveStreamNames: @MainActor () -> [String] = { [] }
        var holdsActivePlayOrSound: @MainActor () -> Bool = { false }
        var needsScreenQuitFlush: @MainActor () -> Bool = { false }
        var flushScreenOnQuit: (@MainActor () async -> Void)?
        var stopStreaming: @MainActor () -> Void = {}
        var reopenMainWindow: (@MainActor () -> Void)?
    }

    private var background: BackgroundPreferenceStore?
    private var announcer: (any BackgroundAnnouncing)?
    private var lifecycle = LifecycleHooks()
    private var dockState: (@MainActor () -> DockMenuState)?
    private var dockActions: DockMenuController.Actions?
    private var dockMenuController: DockMenuController?

    func bind(
        background: BackgroundPreferenceStore,
        announcer: any BackgroundAnnouncing,
        lifecycle: LifecycleHooks = LifecycleHooks(),
        dockState: (@MainActor () -> DockMenuState)? = nil,
        dockActions: DockMenuController.Actions? = nil
    ) {
        self.background = background
        self.announcer = announcer
        self.lifecycle = lifecycle
        self.dockState = dockState
        self.dockActions = dockActions
    }

    func applicationDockMenu(_: NSApplication) -> NSMenu? {
        guard let dockState, let dockActions else { return nil }
        let controller = dockMenuController ?? DockMenuController()
        dockMenuController = controller
        return controller.buildMenu(state: dockState(), actions: dockActions)
    }

    func applicationShouldHandleReopen(_: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag {
            lifecycle.reopenMainWindow?()
        } else {
            activateDish()
        }
        return true
    }

    func applicationShouldTerminateAfterLastWindowClosed(_: NSApplication) -> Bool {
        if lifecycle.holdsActivePlayOrSound() {
            return false
        }
        guard let background else { return true }
        let action = decideWindowCloseAction(backgroundEnabled: background.state.runInBackground, trayAvailable: true)
        if shouldAnnounceBackground(action, alreadyAnnounced: background.state.noticeShown) {
            announcer?.announce()
            background.setNoticeShown(true)
        }
        return action == .quit
    }

    func applicationShouldTerminate(_: NSApplication) -> NSApplication.TerminateReply {
        let liveNames = lifecycle.liveStreamNames()
        if !liveNames.isEmpty {
            let words = L10n.app
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = words.quitWhileStreamingTitle
            alert.informativeText = liveNames.count == 1
                ? words.quitWhileStreamingSingle(liveNames[0])
                : words.quitWhileStreamingMany(liveNames.count)
            alert.addButton(withTitle: words.quit)
            alert.addButton(withTitle: words.cancel)
            guard alert.runModal() == .alertFirstButtonReturn else {
                return .terminateCancel
            }
            lifecycle.stopStreaming()
        }
        guard lifecycle.needsScreenQuitFlush(), let flush = lifecycle.flushScreenOnQuit else {
            return .terminateNow
        }
        var replied = false
        let finishQuit: @MainActor () -> Void = {
            guard !replied else { return }
            replied = true
            NSApplication.shared.reply(toApplicationShouldTerminate: true)
        }
        Task { @MainActor in
            await flush()
            finishQuit()
        }
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            finishQuit()
        }
        return .terminateLater
    }
}
