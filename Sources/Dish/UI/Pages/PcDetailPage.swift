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

    @State private var showingForget = false
    @State private var editingAddress = false
    private let words = L10n.app

    private var state: PcDetailPageState {
        pcDetailPageState(
            PcDetailInputs(
                connectionId: connectionId,
                connections: model.connections + model.discoveredConnections,
                slots: model.slots,
                connectionsFacts: model.connectionsFacts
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
        ScrollView {
            LazyVStack(alignment: .leading, spacing: DishSpace.sectionGap) {
                PcDetailOverviewCard(
                    detail: detail,
                    editingAddress: $editingAddress,
                    copyAddress: copyAddress,
                    submitEditAddress: { isMoonlight, address, udpPort in
                        await submitAddress(detail, isMoonlight: isMoonlight, address: address, udpPort: udpPort)
                    }
                )
                if detail.isLive {
                    PcDetailTelemetryLeaf(connectionId: detail.id, isMoonlight: detail.isMoonlight)
                }
                PcDetailSlotsCard(
                    detail: detail,
                    openBinding: { slotId in
                        navigation.send(.push(.editBinding(slotId: slotId, preselectedConnectionId: nil)))
                    },
                    bindController: { slotId in
                        navigation.send(.push(.editBinding(slotId: slotId, preselectedConnectionId: detail.id)))
                    },
                    openSetup: { navigation.send(.openSetup(seedSlotId: nil)) }
                )
                PcDetailCapabilitiesCard(capabilities: detail.capabilities)
                if let picker = detail.appPicker {
                    moonlightAppCard(picker, hostId: detail.id)
                }
                PcDetailActionsBar(
                    detail: detail,
                    onPrimary: { runPrimary(detail) },
                    onDisconnect: { model.disconnect(detail.id) },
                    onForget: { showingForget = true }
                )
            }
            .dishReadingColumn()
            .padding(.bottom, DishSize.floatingClearance)
        }
    }

    private func submitAddress(
        _ detail: PcDetailLoadedState,
        isMoonlight: Bool,
        address: String,
        udpPort: String
    ) async -> CustomConnectionSubmitResult {
        await submitEditAddressForm(
            model,
            connectionId: detail.id,
            isMoonlight: isMoonlight,
            address: address,
            udpPort: udpPort,
            words: words,
            onMigrated: { migratedId in
                navigation.send(.rebindConnectionId(from: detail.id, to: migratedId))
            }
        )
    }

    private func moonlightAppCard(_ picker: AppPickerState, hostId: String) -> some View {
        VStack(alignment: .leading, spacing: DishSpace.s4) {
            MoonlightAppPicker(state: picker) { appId in
                model.pickMoonlightApp(hostId, appId: appId)
            }
        }
        .padding(DishSpace.s6)
        .background(RoundedRectangle(cornerRadius: DishSize.cardRadius, style: .continuous).fill(DishTheme.surface))
        .overlay(
            RoundedRectangle(cornerRadius: DishSize.cardRadius, style: .continuous)
                .strokeBorder(DishTheme.cardStroke, lineWidth: DishSize.hairline)
        )
    }

    private func copyAddress(_ address: String) {
        pasteboard.copy(address)
        notifications.info(title: words.addressCopied, key: "copy.address")
    }

    private func sceneTarget(for detail: PcDetailLoadedState) -> FocusedCardTarget {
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

    private func runPrimary(_ detail: PcDetailLoadedState) {
        switch detail.primaryAction {
        case .pair, .pairAgain: model.pairConnection(detail.id)
        case .connect, .reconnect, .reconnectNow, .tryAgain: model.reconnect(detail.id)
        case .cancel:
            model.cancelConnectionPairing(detail.id)
            model.disconnect(detail.id)
        case .howToUpdate, .updateDish: navigation.send(.select(.settings))
        case nil: break
        }
    }

    private func runCommand(_ command: CardCommandKind, detail: PcDetailLoadedState) {
        switch command {
        case .pair, .pairAgain: model.pairConnection(detail.id)
        case .connect, .reconnect, .reconnectNow, .pcTryAgain: model.reconnect(detail.id)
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
