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
    /// The bundled third-party notice, read once at launch.
    let licenseNotice: String?

    private let words = L10n.app

    private var state: ShellState {
        shellState(
            navigation.state,
            ShellInputs(
                chrome: model.shellChromeFacts,
                connections: model.connections,
                slots: model.slots,
                mic: model.micIndicator,
                customConnection: model.customConnectionSheet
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
                    initialIsMoonlight: state.customConnection.proto == .moonlight,
                    makeVisual: { isMoonlight, address, isSubmitting in
                        customConnectionKitVisual(isMoonlight: isMoonlight, draftAddress: address, isSubmitting: isSubmitting)
                    },
                    submit: { isMoonlight, address, udpPort in
                        await submitCustomConnectionForm(model, isMoonlight: isMoonlight, address: address, udpPort: udpPort)
                    },
                    onCancel: model.dismissCustomConnection
                )
            }
        }
        .onAppear { model.windowAppeared() }
        .onDisappear { model.windowDisappeared() }
        .onMeasuredWidthChange { width in
            updateWindowWidth(width)
        }
    }

    private var shell: some View {
        NavigationSplitView(columnVisibility: navigation.columnVisibility) {
            RailView(state: state, select: select, setUp: openSetup)
                .navigationSplitViewColumnWidth(min: railWidth, ideal: railWidth, max: railWidth)
        } detail: {
            VStack(alignment: .leading, spacing: 0) {
                ShellHeader(state: state, backLabel: words.back, actions: headerActions)
                NavigationStack(path: navigation.path) {
                    root
                        .shellPage()
                        .navigationDestination(for: Page.self, destination: pushed)
                }
            }
            .background(DishTheme.background)
        }
        .overlay(alignment: .bottom) {
            NotificationOverlay()
        }
        .onChange(of: model.pairingTarget?.id) { _, id in showPairing(id) }
        .onChange(of: model.moonlightPin?.id) { _, id in showMoonlightPin(id) }
    }

    private var headerActions: ShellHeader.Actions {
        ShellHeader.Actions(
            back: back,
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
        case .moonlightHosts: MoonlightHostsPage().shellPage()
        case let .controller(slotId): ControllerPage(slotId: slotId).shellPage()
        case let .pcDetail(connectionId): PcDetailPage(connectionId: connectionId).shellPage()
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
        licensesPageState(notice: licenseNotice, appVersion: model.shellChromeFacts.update.currentVersion)
    }

    private func updateWindowWidth(_ width: CGFloat) {
        navigation.send(.windowMetricsChanged(windowWidth: width, cardWidth: DishSize.desktopCardWidth))
    }

    private func select(_ destination: Destination) {
        navigation.send(.select(destination))
    }

    private func back() {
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
}

private extension View {
    func shellPage() -> some View {
        frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(DishTheme.background)
            .navigationBarBackButtonHidden(true)
    }
}
