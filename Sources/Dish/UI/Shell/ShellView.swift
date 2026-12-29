// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishEngine
import SwiftUI

/// The one window: the 4-place rail with reactive auto-collapse (D-63, D-65)
/// as the split view's sidebar, and the content column with the shell header
/// over a navigation stack whose root is the rail's destination.
struct ShellView: View {

    @Environment(SettingsStore.self) var settingsStore
    @Environment(ConnectionsStore.self) var connections
    @Environment(ControllersStore.self) var controllers
    @Environment(PlaySessionStore.self) var playSession
    @Environment(NavigationStore.self) var navigation
    @SceneStorage("dish.rootDestination") private var storedDestination = Destination.home.rawValue
    let loadLicenseNotice: () -> String?

    private let words = L10n.app

    private var state: ShellState {
        let pairing = connections.pairing
        return shellState(
            navigation.state,
            ShellInputs(
                chrome: settingsStore.chromeFacts,
                connections: connections.connections,
                slots: controllers.slots,
                mic: controllers.micIndicator,
                customConnection: pairing.customConnectionSheet,
                openPairing: pairing.openPairing,
                pairingOverlayVisible: pairing.pairingOverlayVisible,
                moonlightPin: pairing.moonlightPin,
                moonlightPinOverlayVisible: pairing.moonlightPinOverlayVisible,
                multiStreamJoinPrompt: playSession.overlay.activeJoinPrompt
            )
        )
    }

    private var railWidth: CGFloat {
        navigation.state.railCollapsed ? DishSize.railCompact : DishSize.railExpanded
    }

    var body: some View {
        ZStack {
            shell
            if navigation.state.showingWelcome {
                WelcomeView()
            }
            if state.customConnection.isPresented {
                CustomConnectionOverlay(
                    initialChoice: customConnectionChoice(from: state.customConnection.proto),
                    initialAddress: state.customConnection.initialAddress,
                    initialUdpPort: state.customConnection.initialUdpPort,
                    makeVisual: { choice, address, isSubmitting in
                        customConnectionKitVisual(choice: choice, draftAddress: address, isSubmitting: isSubmitting)
                    },
                    submit: { choice, address, udpPort in
                        await submitCustomConnectionForm(connections, choice: choice, address: address, udpPort: udpPort)
                    },
                    onCancel: connections.dismissCustomConnection
                )
                .id(state.customConnection.generation)
            }
            if let pairingOverlay = state.pairingOverlay {
                PairingOverlay(
                    title: pairingOverlay.title,
                    closeHelp: pairingOverlay.closeHelp,
                    openPairing: pairingOverlay.openPairing,
                    onHide: { connections.perform(.minimizePairingOverlay) }
                )
                .id(pairingOverlay.openPairing.server.id)
            }
            if let moonlightOverlay = state.moonlightPinOverlay {
                MoonlightPinOverlay(
                    title: moonlightOverlay.title,
                    closeHelp: moonlightOverlay.closeHelp,
                    state: moonlightOverlay.pin.card,
                    onHide: { connections.perform(.minimizeMoonlightPinOverlay) },
                    cancel: { connections.perform(.cancelMoonlightPairing(moonlightOverlay.pin.hostId)) },
                    newCode: { connections.perform(.newMoonlightCode(moonlightOverlay.pin.hostId)) }
                )
                .id(moonlightOverlay.pin.hostId)
            }
            if let joinPrompt = state.multiStreamJoinPrompt {
                ZStack {
                    DishTheme.scrim
                    MultiStreamJoinPopover(
                        prompt: joinPrompt,
                        onWatchTogether: {
                            playSession.performMultiStream(.joinAttach(
                                connectionId: joinPrompt.connectionId,
                                displayId: joinPrompt.activeDisplayId,
                                appId: joinPrompt.appId
                            ))
                        },
                        onOwnVirtualScreen: {
                            playSession.performMultiStream(.joinVirtual(
                                connectionId: joinPrompt.connectionId,
                                appId: joinPrompt.appId
                            ))
                        },
                        onStartPhysicalScreen: { displayId in
                            playSession.performMultiStream(.joinPhysical(
                                connectionId: joinPrompt.connectionId,
                                displayId: displayId,
                                appId: joinPrompt.appId
                            ))
                        },
                        onTakeOver: {
                            playSession.performMultiStream(.joinTakeOver(
                                connectionId: joinPrompt.connectionId,
                                appId: joinPrompt.appId
                            ))
                        },
                        onCancel: { playSession.performMultiStream(.dismissJoinPrompt) }
                    )
                }
                .onExitCommand { playSession.performMultiStream(.dismissJoinPrompt) }
            }
        }
        .onAppear {
            settingsStore.windowAppeared()
            navigation.restoreRootDestinationIfNeeded(storedRawValue: storedDestination)
        }
        .onDisappear { settingsStore.windowDisappeared() }
        .onChange(of: navigation.state.destination) { _, next in
            storedDestination = next.rawValue
        }
        .onMeasuredWidthChange { width in
            updateWindowWidth(width)
        }
    }

    private var shell: some View {
        NavigationSplitView(columnVisibility: navigation.columnVisibility) {
            RailView(state: state, select: select, setUp: openSetup)
                .navigationSplitViewColumnWidth(min: railWidth, ideal: railWidth, max: railWidth)
        } detail: {
            NavigationStack(path: navigation.path) {
                root
                    .shellPage()
                    .navigationDestination(for: Page.self, destination: pushed)
            }
            .background(DishTheme.background)
            .navigationTitle(state.title)
            .navigationSubtitle(state.subtitle)
            .toolbar {
                if state.showsBack {
                    ToolbarItem(placement: .navigation) {
                        Button(action: back) {
                            Image(systemName: "chevron.left")
                        }
                        .help(words.back)
                        .accessibilityLabel(words.back)
                    }
                }
                if let pill = state.pill {
                    ToolbarItem(placement: .automatic) {
                        LiveStreamingPillLeaf(baseState: pill, actions: headerActions, mic: state.mic)
                    }
                }
            }
        }
        .overlay(alignment: .bottom) {
            NotificationOverlay()
        }
        .onChange(of: connections.pairing.pairingTarget?.id) { _, id in showPairing(id) }
        .onChange(of: connections.pairing.moonlightPin?.id) { _, id in showMoonlightPin(id) }
        .onChange(of: state.validSlotIds) { _, ids in pruneControllers(ids) }
        .onChange(of: state.validConnectionIds) { _, ids in pruneConnections(ids) }
    }

    private var headerActions: ShellHeader.Actions {
        ShellHeader.Actions(
            configure: configure,
            toggleMic: controllers.toggleAllMics,
            openPc: openPc,
            reconnectPc: { connections.perform(.reconnect($0)) },
            disconnectPc: { connections.perform(.disconnect($0)) },
            reconnectAllTrouble: reconnectAllTrouble
        )
    }

    @ViewBuilder
    private var root: some View {
        switch navigation.state.destination {
        case .home: HomePage()
        case .controllers: ControllersPage()
        case .connections: ConnectionsPage()
        case .settings: SettingsPage()
        }
    }

    @ViewBuilder
    private func pushed(_ page: Page) -> some View {
        switch page {
        case .diagnostics: DiagnosticsPage().shellPage()
        case let .inspector(slotId): InspectorPage(slotId: slotId).shellPage()
        case .crashReport: CrashReportPage().shellPage()
        case .licenses: LicensesPage(state: licensesState).shellPage()
        case let .controller(slotId): ControllerPage(slotId: slotId).shellPage()
        case let .editBinding(slotId, preselected):
            EditBindingPage(slotId: slotId, preselectedConnectionId: preselected).shellPage()
        case let .pcDetail(connectionId, scrollToScreen):
            PcDetailPage(connectionId: connectionId, scrollToScreen: scrollToScreen).shellPage()
        case let .appLibrary(connectionId):
            AppLibraryPage(connectionId: connectionId).shellPage()
        case let .deadZones(slotId): DeadZonesPage(slotId: slotId).shellPage()
        case let .setup(seedSlotId): SetupPage(seedSlotId: seedSlotId).shellPage()
        case .help: HelpPage().shellPage()
        case let .checkButtons(slotId): CheckButtonsPage(slotId: slotId).shellPage()
        case let .helpSupport(deviceKey): HelpSupportPage(deviceKey: deviceKey).shellPage()
        case let .supportReport(category): SupportReportPage(category: category).shellPage()
        case .support: SupportPage().shellPage()
        }
    }

    private var licensesState: LicensesPageState {
        licensesPageState(notice: loadLicenseNotice(), appVersion: settingsStore.chromeFacts.update.currentVersion)
    }

    private func updateWindowWidth(_ width: CGFloat) {
        navigation.send(.windowMetricsChanged(windowWidth: width, cardWidth: DishSize.desktopCardWidth))
    }

    private func select(_ destination: Destination) {
        navigation.send(.select(destination))
    }

    private func back() {
        if case .setup = navigation.state.path.last, connections.trySetupStepBack() {
            return
        }
        navigation.send(.pop)
    }

    private func openSetup() {
        navigation.send(.openSetup(seedSlotId: nil))
    }

    private func configure() {
        navigation.send(.select(.settings))
    }

    private func openPc(_ connectionId: String) {
        navigation.send(.push(.pcDetail(connectionId: connectionId)))
    }

    private func reconnectAllTrouble() {
        guard let rows = state.pill?.rows else { return }
        for row in rows where row.reconnectLabel != nil {
            connections.perform(.reconnect(row.id))
        }
    }

    private func showPairing(_ serverId: String?) {
        if serverId != nil {
            navigation.send(.pairingCardOpened)
        }
    }

    private func showMoonlightPin(_ hostId: String?) {
        if hostId != nil {
            navigation.send(.moonlightPinOpened)
        }
    }

    private func pruneControllers(_ ids: [String]) {
        navigation.send(.pruneMissingControllers(validSlotIds: Set(ids)))
    }

    private func pruneConnections(_ ids: [String]) {
        navigation.send(.pruneMissingConnections(validConnectionIds: Set(ids)))
    }
}

private extension View {
    func shellPage() -> some View {
        frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(DishTheme.background)
            .navigationBarBackButtonHidden(true)
    }
}
