// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishEngine
import SwiftUI

/// The one window: the 4-place rail with reactive auto-collapse (D-63, D-65)
/// as the split view's sidebar, and the content column with the shell header
/// over a navigation stack whose root is the rail's destination.
struct ShellView: View {

    @Environment(AppModel.self) var model
    @Environment(NavigationStore.self) var navigation
    @SceneStorage("dish.rootDestination") private var storedDestination = Destination.home.rawValue
    /// Deferred loader for the bundled third-party notice, read only when `LicensesPage` opens.
    let loadLicenseNotice: () -> String?

    private let words = L10n.app

    private var state: ShellState {
        shellState(
            navigation.state,
            ShellInputs(
                chrome: model.shellChromeFacts,
                connections: model.connections,
                slots: model.slots,
                mic: model.micIndicator,
                customConnection: model.customConnectionSheet,
                openPairing: model.openPairing,
                pairingOverlayVisible: model.pairingOverlayVisible,
                moonlightPin: model.moonlightPin,
                moonlightPinOverlayVisible: model.moonlightPinOverlayVisible,
                multiStreamJoinPrompt: model.activeMultiStreamJoinPrompt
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
                        await submitCustomConnectionForm(model, choice: choice, address: address, udpPort: udpPort)
                    },
                    onCancel: model.dismissCustomConnection
                )
                .id(state.customConnection.generation)
            }
            if let pairingOverlay = state.pairingOverlay {
                PairingOverlay(
                    title: pairingOverlay.title,
                    closeHelp: pairingOverlay.closeHelp,
                    openPairing: pairingOverlay.openPairing,
                    onHide: model.minimizePairingOverlay
                )
                .id(pairingOverlay.openPairing.server.id)
            }
            if let moonlightOverlay = state.moonlightPinOverlay {
                MoonlightPinOverlay(
                    title: moonlightOverlay.title,
                    closeHelp: moonlightOverlay.closeHelp,
                    state: moonlightOverlay.pin.card,
                    onHide: model.minimizeMoonlightPinOverlay,
                    cancel: { model.cancelMoonlightPairing(moonlightOverlay.pin.hostId) },
                    newCode: { model.newMoonlightCode(moonlightOverlay.pin.hostId) }
                )
                .id(moonlightOverlay.pin.hostId)
            }
            if let joinPrompt = state.multiStreamJoinPrompt {
                ZStack {
                    DishTheme.scrim
                    MultiStreamJoinPopover(
                        prompt: joinPrompt,
                        onWatchTogether: {
                            model.joinMultiStreamAttach(
                                connectionId: joinPrompt.connectionId,
                                displayId: joinPrompt.activeDisplayId,
                                appId: joinPrompt.appId
                            )
                        },
                        onOwnVirtualScreen: {
                            model.joinMultiStreamVirtual(
                                connectionId: joinPrompt.connectionId,
                                appId: joinPrompt.appId
                            )
                        },
                        onStartPhysicalScreen: { displayId in
                            model.joinMultiStreamPhysical(
                                connectionId: joinPrompt.connectionId,
                                displayId: displayId,
                                appId: joinPrompt.appId
                            )
                        },
                        onTakeOver: {
                            model.joinMultiStreamTakeOver(
                                connectionId: joinPrompt.connectionId,
                                appId: joinPrompt.appId
                            )
                        },
                        onCancel: model.dismissMultiStreamJoinPrompt
                    )
                }
                .onExitCommand(perform: model.dismissMultiStreamJoinPrompt)
            }
        }
        .onAppear {
            model.windowAppeared()
            navigation.restoreRootDestinationIfNeeded(storedRawValue: storedDestination)
        }
        .onDisappear { model.windowDisappeared() }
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
        .onChange(of: model.pairingTarget?.id) { _, id in showPairing(id) }
        .onChange(of: model.moonlightPin?.id) { _, id in showMoonlightPin(id) }
        .onChange(of: state.validSlotIds) { _, ids in pruneControllers(ids) }
        .onChange(of: state.validConnectionIds) { _, ids in pruneConnections(ids) }
    }

    private var headerActions: ShellHeader.Actions {
        ShellHeader.Actions(
            configure: configure,
            toggleMic: model.toggleAllMics,
            openPc: openPc,
            reconnectPc: model.reconnect,
            disconnectPc: model.disconnect,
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
        licensesPageState(notice: loadLicenseNotice(), appVersion: model.shellChromeFacts.update.currentVersion)
    }

    private func updateWindowWidth(_ width: CGFloat) {
        navigation.send(.windowMetricsChanged(windowWidth: width, cardWidth: DishSize.desktopCardWidth))
    }

    private func select(_ destination: Destination) {
        navigation.send(.select(destination))
    }

    private func back() {
        if case .setup = navigation.state.path.last, model.trySetupStepBack() {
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
            model.reconnect(row.id)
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
