// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishEngine
import SwiftUI

/// Place 3 detail: Enhanced Satellite + Moonlight PC detail page (D-70, D-75, D-88).
struct PcDetailPage: View {

    @Environment(ConnectionsStore.self) var connections
    @Environment(PlaySessionStore.self) var playSession
    @Environment(ControllersStore.self) var controllers
    @Environment(SettingsStore.self) var settingsStore
    @Environment(NavigationStore.self) var navigation
    @Environment(DishNotificationCenter.self) var notifications
    @Environment(\.pasteboard) private var pasteboard

    let connectionId: String
    var scrollToScreen = false

    @State private var showingForget = false
    @State private var editingAddress = false
    private let words = L10n.app

    private var state: PcDetailPageState {
        pcDetailPageState(
            PcDetailInputs(
                connectionId: connectionId,
                connections: connections.connections + connections.discoveredConnections,
                slots: controllers.slots,
                connectionsFacts: connections.facts,
                screenSnapshots: playSession.snapshots,
                rememberedScreenGrants: playSession.rememberedGrants,
                playWindowOpenConnectionId: playSession.openConnectionId,
                heldScreenViewerTagHex: playSession.heldViewerTagHex,
                openPairing: connections.pairing.openPairing,
                moonlightPin: connections.pairing.moonlightPin,
                wakingConnectionIds: connections.wake.wakingIds,
                wakeFailedConnectionIds: connections.wake.failedIds,
                globalStreamSettings: settingsStore.preferences.globalStreamSettings,
                pcStreamOverride: connections.pcStreamOverride(for: connectionId),
                hostCapabilities: connections.hostCapabilityGate(for: connectionId),
                displayMetrics: settingsStore.displayMetrics,
                clipboardSyncEnabled: connections.clipboardSyncEnabled(for: connectionId),
                swapCommandControl: connections.swapCommandControl(for: connectionId)
            ),
            words: words
        )
    }

    var body: some View {
        switch state {
        case let .missing(title, message):
            EmptyStateCard(title: title, message: message)
                .dishReadingColumn()
                .frame(maxHeight: .infinity, alignment: .top)
        case let .loaded(detail):
            loadedBody(detail)
        }
    }

    private func loadedBody(_ detail: PcDetailLoadedState) -> some View {
        scrollContent(detail)
            .focusedSceneValue(\.focusedCardTarget, sceneTarget(for: detail))
            .confirmationDialog(detail.forgetConfirm.title, isPresented: $showingForget, titleVisibility: .visible) {
                Button(detail.forgetConfirm.confirm, role: .destructive) {
                    showingForget = false
                    connections.perform(.forget(detail.id))
                    navigation.send(.pop)
                }
                Button(detail.forgetConfirm.cancel, role: .cancel) {
                    showingForget = false
                }
            } message: {
                Text(detail.forgetConfirm.message)
            }
    }

    private func scrollContent(_ detail: PcDetailLoadedState) -> some View {
        ScrollViewReader { proxy in
            ScrollView {
                scrollStack(detail)
                    .dishReadingColumn()
                    .padding(.bottom, DishSize.floatingClearance)
            }
            .onAppear {
                if scrollToScreen {
                    proxy.scrollTo("screen-and-sound", anchor: .top)
                }
            }
            .onDisappear {
                playSession.performPlay(.cancelPendingTilePress)
            }
        }
    }

    private func scrollStack(_ detail: PcDetailLoadedState) -> some View {
        LazyVStack(alignment: .leading, spacing: DishSpace.sectionGap) {
            activePairingSection(detail)
            PcDetailOverviewCard(
                detail: detail,
                editingAddress: $editingAddress,
                copyAddress: copyAddress,
                submitEditAddress: { choice, address, udpPort in
                    await submitAddress(detail, choice: choice, address: address, udpPort: udpPort)
                }
            )
            if detail.isLive {
                PcDetailTelemetryLeaf(connectionId: detail.id, isMoonlight: detail.isMoonlight)
            }
            if let screen = detail.screen {
                screenSectionView(detail, screen: screen)
                    .id("screen-and-sound")
            }
            PcDetailSlotsCard(
                detail: detail,
                openBinding: { navigation.send(.push(.editBinding(slotId: $0, preselectedConnectionId: nil))) },
                bindController: { navigation.send(.push(.editBinding(slotId: $0, preselectedConnectionId: detail.id))) },
                openSetup: { navigation.send(.openSetup(seedSlotId: nil)) }
            )
            PcDetailCapabilitiesCard(capabilities: detail.capabilities)
            advancedDetailSections(detail)
            PcDetailActionsBar(
                detail: detail,
                onPrimary: { runPrimary(detail) },
                onDisconnect: { connections.perform(.disconnect(detail.id)) },
                onForget: { showingForget = true }
            )
        }
    }

    @ViewBuilder
    private func activePairingSection(_ detail: PcDetailLoadedState) -> some View {
        if let pairing = detail.activePairing {
            PcDetailActivePairingBanner(
                state: pairing,
                onShowPairing: {
                    if pairing.isMoonlightPin {
                        connections.perform(.showMoonlightPinOverlay)
                    } else {
                        connections.perform(.showPairingOverlay)
                    }
                },
                onCancel: {
                    if pairing.isMoonlightPin {
                        connections.perform(.cancelMoonlightPairing(pairing.serverId))
                    } else {
                        connections.perform(.cancelPairing(pairing.serverId))
                    }
                }
            )
        }
    }

    @ViewBuilder
    private func advancedDetailSections(_ detail: PcDetailLoadedState) -> some View {
        if let picker = detail.appPicker {
            moonlightAppCard(picker, detail: detail)
        } else if detail.canOpenAppLibrary {
            moonlightLibraryFooterCard(detail: detail)
        }
        if let quality = detail.streamQuality {
            PcDetailStreamQualityCard(
                visual: quality,
                onChange: { connections.perform(.setPcStreamOverride($0, connectionId: detail.id)) },
                onReset: { connections.perform(.resetPcStreamOverride(connectionId: detail.id)) }
            )
        }
        if let advanced = detail.advanced {
            PcDetailPowerAndAdvancedCard(
                state: advanced,
                onSelectProtocol: { selectProtocol($0, from: detail.id) },
                onSaveMacAddress: { connections.perform(.setMacAddress($0, connectionId: detail.id)) },
                onToggleClipboardSync: { connections.perform(.setClipboardSync($0, connectionId: detail.id)) },
                onToggleSwapCmdCtrl: { connections.perform(.setSwapCommandControl($0, connectionId: detail.id)) },
                onSleepPc: { connections.perform(.sleep(detail.id)) }
            )
        }
    }

    private func screenSectionView(_ detail: PcDetailLoadedState, screen: PcDetailScreenState) -> some View {
        PcDetailScreenSection(
            connectionId: detail.id,
            screenState: screen,
            onPlayApp: { playSession.performPlay(.playApp(connectionId: detail.id, appId: $0)) },
            onCloseApp: { playSession.performPlay(.closeApp(connectionId: detail.id, appId: $0, appName: $1)) },
            onForceCloseApp: { playSession.performPlay(.forceCloseApp(connectionId: detail.id, appId: $0, appName: $1)) },
            onOpenAppLibrary: { navigation.send(.push(.appLibrary(connectionId: detail.id))) },
            onShowOff: { playSession.performPlay(.stop(connectionId: detail.id, alsoStopSoundHere: false)) },
            onShowHere: { playSession.performPlay(.showHere(connectionId: detail.id)) },
            onShowCast: { playSession.performPlay(.showOnCast(connectionId: detail.id, targetId: $0)) },
            onSoundWithScreen: { playSession.performPlay(.setSoundWithScreen(connectionId: detail.id)) },
            onSoundHere: { playSession.performPlay(.setSoundHere(connectionId: detail.id)) },
            onSoundOff: { playSession.performPlay(.setSoundOff(connectionId: detail.id)) },
            onTargetsPollingChanged: { playSession.performPlay(.setTargetsPolling(connectionId: $0 ? detail.id : nil)) }
        )
    }
}

private extension PcDetailPage {
    func submitAddress(
        _ detail: PcDetailLoadedState,
        choice: CustomConnectionProtocolChoice,
        address: String,
        udpPort: String
    ) async -> CustomConnectionSubmitResult {
        await submitEditAddressForm(
            connections,
            connectionId: detail.id,
            choice: choice,
            address: address,
            udpPort: udpPort,
            words: words,
            onMigrated: { migratedId in
                navigation.send(.rebindConnectionId(from: detail.id, to: migratedId))
            }
        )
    }

    func moonlightAppCard(_ picker: AppPickerState, detail: PcDetailLoadedState) -> some View {
        VStack(alignment: .leading, spacing: DishSpace.s4) {
            MoonlightAppPicker(state: picker) { appId in
                connections.perform(.pickMoonlightApp(hostId: detail.id, appId: appId))
            }
            HStack(spacing: DishSpace.s3) {
                Button(detail.playAppLabel) {
                    playSession.performPlay(.playApp(connectionId: detail.id, appId: picker.selection))
                }
                .buttonStyle(.borderedProminent)
                .tint(DishTheme.primary)
                .buttonBorderShape(.roundedRectangle(radius: DishSize.controlRadius))

                Button(detail.allAppsLabel) {
                    navigation.send(.push(.appLibrary(connectionId: detail.id)))
                }
                .buttonStyle(.bordered)
                .buttonBorderShape(.roundedRectangle(radius: DishSize.controlRadius))

                if detail.canCloseMoonlightApp {
                    Button(detail.closeAppLabel, role: .destructive) {
                        playSession.performPlay(.closeApp(connectionId: detail.id, appId: picker.selection, appName: ""))
                    }
                    .buttonStyle(.bordered)
                    .buttonBorderShape(.roundedRectangle(radius: DishSize.controlRadius))
                }
            }
            if let castNote = detail.moonlightCastNote {
                Text(castNote)
                    .dishFont(.caption)
                    .foregroundColor(DishTheme.muted)
            }
        }
        .padding(DishSpace.s6)
        .background(RoundedRectangle(cornerRadius: DishSize.cardRadius, style: .continuous).fill(DishTheme.surface))
        .overlay(
            RoundedRectangle(cornerRadius: DishSize.cardRadius, style: .continuous)
                .strokeBorder(DishTheme.cardStroke, lineWidth: DishSize.hairline)
        )
    }

    func moonlightLibraryFooterCard(detail: PcDetailLoadedState) -> some View {
        VStack(alignment: .leading, spacing: DishSpace.s3) {
            Button(detail.allAppsLabel) {
                navigation.send(.push(.appLibrary(connectionId: detail.id)))
            }
            .buttonStyle(.bordered)
            .buttonBorderShape(.roundedRectangle(radius: DishSize.controlRadius))
            if let castNote = detail.moonlightCastNote {
                Text(castNote)
                    .dishFont(.caption)
                    .foregroundColor(DishTheme.muted)
            }
        }
        .padding(DishSpace.s6)
        .background(RoundedRectangle(cornerRadius: DishSize.cardRadius, style: .continuous).fill(DishTheme.surface))
        .overlay(
            RoundedRectangle(cornerRadius: DishSize.cardRadius, style: .continuous)
                .strokeBorder(DishTheme.cardStroke, lineWidth: DishSize.hairline)
        )
    }

    func selectProtocol(_ proto: HostProtocolKind?, from currentId: String) {
        let resolvedId = connections.setPreferredProtocol(proto, for: currentId)
        navigation.send(.rebindConnectionId(from: currentId, to: resolvedId))
    }

    func copyAddress(_ address: String) {
        pasteboard.copy(address)
        notifications.info(title: words.addressCopied, key: "copy.address")
    }

    func sceneTarget(for detail: PcDetailLoadedState) -> FocusedCardTarget {
        let groups = pcCardCommandGroups(detail.commandSpec, words: words)
        return FocusedCardTarget(
            id: detail.id,
            kind: .pc,
            groups: groups,
            canOpen: false,
            copyableText: detail.copyableText
        ) { command in
            runCommand(command, detail: detail)
        }
    }

    func runPrimary(_ detail: PcDetailLoadedState) {
        switch detail.primaryAction {
        case .pair, .pairAgain: connections.perform(.pair(detail.id))
        case .connect, .reconnect, .reconnectNow, .tryAgain: connections.perform(.reconnect(detail.id))
        case .wakePc: connections.perform(.wake(detail.id))
        case .cancel:
            connections.perform(.cancelConnectionPairing(detail.id))
            connections.perform(.disconnect(detail.id))
        case .howToUpdate, .updateDish: navigation.send(.select(.settings))
        case nil: break
        }
    }

    func runCommand(_ command: CardCommandKind, detail: PcDetailLoadedState) {
        switch command {
        case .pair, .pairAgain: connections.perform(.pair(detail.id))
        case .connect, .reconnect, .reconnectNow, .pcTryAgain: connections.perform(.reconnect(detail.id))
        case .wakePc: connections.perform(.wake(detail.id))
        case .cancel:
            connections.perform(.cancelConnectionPairing(detail.id))
            connections.perform(.disconnect(detail.id))
        case .disconnect: connections.perform(.disconnect(detail.id))
        case .howToUpdate, .updateDish: navigation.send(.select(.settings))
        case .forget: showingForget = true
        default: break
        }
    }
}
