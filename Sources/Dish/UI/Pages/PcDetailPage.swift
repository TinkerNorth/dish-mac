// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishEngine
import SwiftUI

/// Place 3 detail: Enhanced Satellite + Moonlight PC detail page (D-70, D-75, D-88).
/// Supports inline `Edit address` without corrupting TLS pins, compact live telemetry
/// isolated via `PcDetailTelemetryLeaf`, `+ Bind a controller` pre-targeting this PC,
/// bound controller rows pushing `EditBindingPage`, Moonlight app picker, and Forget confirmation.
struct PcDetailPage: View {

    @Environment(AppModel.self) var model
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
                connections: model.connections + model.discoveredConnections,
                slots: model.slots,
                connectionsFacts: model.connectionsFacts,
                screenSnapshots: model.screenSnapshots,
                rememberedScreenGrants: model.rememberedScreenGrants,
                playWindowOpenConnectionId: model.playWindowOpenConnectionId,
                heldScreenViewerTagHex: model.heldScreenViewerTagHex,
                openPairing: model.openPairing,
                moonlightPin: model.moonlightPin,
                wakingConnectionIds: model.wakingConnectionIds,
                wakeFailedConnectionIds: model.wakeFailedConnectionIds,
                globalStreamSettings: model.preferenceFacts.globalStreamSettings,
                pcStreamOverride: model.pcStreamOverride(for: connectionId),
                hostCapabilities: model.hostCapabilityGate(for: connectionId),
                displayMetrics: model.displayMetrics,
                clipboardSyncEnabled: model.clipboardSyncEnabled(for: connectionId),
                swapCommandControl: model.swapCommandControl(for: connectionId)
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
                    model.forget(detail.id)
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
                model.cancelPendingPlayTilePress()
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
                onDisconnect: { model.disconnect(detail.id) },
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
                        model.showMoonlightPinOverlay()
                    } else {
                        model.showPairingOverlay()
                    }
                },
                onCancel: {
                    if pairing.isMoonlightPin {
                        model.cancelMoonlightPairing(pairing.serverId)
                    } else {
                        model.cancelPairing(pairing.serverId)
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
                onChange: { model.setPcStreamOverride($0, for: detail.id) },
                onReset: { model.resetPcStreamOverride(for: detail.id) }
            )
        }
        if let advanced = detail.advanced {
            PcDetailPowerAndAdvancedCard(
                state: advanced,
                onSelectProtocol: { model.setPreferredProtocol($0, for: detail.id) },
                onSaveMacAddress: { model.setMacAddress($0, for: detail.id) },
                onToggleClipboardSync: { model.setClipboardSyncEnabled($0, for: detail.id) },
                onToggleSwapCmdCtrl: { model.setSwapCommandControl($0, for: detail.id) },
                onSleepPc: { model.sleepPc(connectionId: detail.id) }
            )
        }
    }

    private func screenSectionView(_ detail: PcDetailLoadedState, screen: PcDetailScreenState) -> some View {
        PcDetailScreenSection(
            connectionId: detail.id,
            screenState: screen,
            onPlayApp: { model.playApp(connectionId: detail.id, appId: $0) },
            onCloseApp: { appId, appName in
                model.closeScreenApp(connectionId: detail.id, appId: appId, appName: appName)
            },
            onForceCloseApp: { appId, appName in
                model.forceCloseScreenApp(connectionId: detail.id, appId: appId, appName: appName)
            },
            onOpenAppLibrary: { navigation.send(.push(.appLibrary(connectionId: detail.id))) },
            onShowOff: { model.stopScreen(connectionId: detail.id, alsoStopSoundHere: false) },
            onShowHere: { model.showScreenHere(connectionId: detail.id) },
            onShowCast: { model.showScreenOnCast(connectionId: detail.id, targetId: $0) },
            onSoundWithScreen: { model.setScreenSoundWithScreen(connectionId: detail.id) },
            onSoundHere: { model.setScreenSoundHere(connectionId: detail.id) },
            onSoundOff: { model.setScreenSoundOff(connectionId: detail.id) },
            onTargetsPollingChanged: { polling in
                model.setScreenTargetsPolling(connectionId: polling ? detail.id : nil)
            }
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
            model,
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
                model.pickMoonlightApp(detail.id, appId: appId)
            }
            HStack(spacing: DishSpace.s3) {
                Button(detail.playAppLabel) {
                    model.playApp(connectionId: detail.id, appId: picker.selection)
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
                        model.closeScreenApp(connectionId: detail.id, appId: picker.selection, appName: "")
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
        case .pair, .pairAgain: model.pairConnection(detail.id)
        case .connect, .reconnect, .reconnectNow, .tryAgain: model.reconnect(detail.id)
        case .wakePc: model.wakePc(connectionId: detail.id)
        case .cancel:
            model.cancelConnectionPairing(detail.id)
            model.disconnect(detail.id)
        case .howToUpdate, .updateDish: navigation.send(.select(.settings))
        case nil: break
        }
    }

    func runCommand(_ command: CardCommandKind, detail: PcDetailLoadedState) {
        switch command {
        case .pair, .pairAgain: model.pairConnection(detail.id)
        case .connect, .reconnect, .reconnectNow, .pcTryAgain: model.reconnect(detail.id)
        case .wakePc: model.wakePc(connectionId: detail.id)
        case .cancel:
            model.cancelConnectionPairing(detail.id)
            model.disconnect(detail.id)
        case .disconnect: model.disconnect(detail.id)
        case .howToUpdate, .updateDish: navigation.send(.select(.settings))
        case .forget: showingForget = true
        default: break
        }
    }
}
