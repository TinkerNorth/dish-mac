// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishEngine
import SwiftUI

/// Unified Satellite + Moonlight PC detail page (D-70, D-75): link status,
/// address, TOFU fingerprint, protocol/mouse-control/haptic-audio capabilities,
/// adaptive `SlotMeterView` with "elsewhere" count, bound controllers list,
/// Moonlight app picker, and PC-owned actions + Forget confirmation naming pads.
struct PcDetailPage: View {

    @Environment(AppModel.self) var model
    @Environment(NavigationStore.self) var navigation
    @Environment(DishNotificationCenter.self) var notifications
    @Environment(\.pasteboard) private var pasteboard

    let connectionId: String

    @State private var showingForget = false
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
        ScrollView {
            LazyVStack(alignment: .leading, spacing: DishSpace.sectionGap) {
                overviewCard(detail)
                slotsCard(detail)
                capabilitiesCard(detail)
                if let picker = detail.appPicker {
                    moonlightAppCard(picker, hostId: detail.id)
                }
                actionsSection(detail)
            }
            .dishReadingColumn()
            .padding(.bottom, DishSize.floatingClearance)
        }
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

    private func overviewCard(_ detail: PcDetailLoadedState) -> some View {
        VStack(alignment: .leading, spacing: DishSpace.s5) {
            overviewHeaderRow(detail)
            Divider().background(DishTheme.outline)
            VStack(alignment: .leading, spacing: DishSpace.s2) {
                Text(detail.fingerprintLabel)
                    .dishFont(.caption)
                    .foregroundColor(DishTheme.muted)
                Text(detail.fingerprintValue)
                    .dishFont(.monoDetail, tabular: true)
                    .foregroundColor(DishTheme.onSurface)
                    .textSelection(.enabled)
            }
        }
        .padding(DishSpace.s6)
        .background(RoundedRectangle(cornerRadius: DishSize.cardRadius, style: .continuous).fill(DishTheme.surface))
        .overlay(
            RoundedRectangle(cornerRadius: DishSize.cardRadius, style: .continuous)
                .strokeBorder(DishTheme.cardStroke, lineWidth: DishSize.hairline)
        )
    }

    private func overviewHeaderRow(_ detail: PcDetailLoadedState) -> some View {
        HStack(spacing: DishSpace.s5) {
            if detail.isMoonlight {
                Image(systemName: "desktopcomputer")
                    .dishFont(.tileGlyph)
                    .foregroundColor(DishTheme.brandGlyph)
            } else {
                BrandIcon(kind: .satellite, state: .default, size: DishSize.glyphMd)
            }
            VStack(alignment: .leading, spacing: DishSpace.s1) {
                Text(detail.name)
                    .dishFont(.title3)
                    .foregroundColor(DishTheme.onSurface)
                HStack(spacing: DishSpace.s3) {
                    Text(detail.kindLabel)
                        .dishFont(.caption)
                        .foregroundColor(DishTheme.muted)
                    Text(detail.address)
                        .dishFont(.monoDetail, tabular: true)
                        .foregroundColor(DishTheme.muted)
                        .textSelection(.enabled)
                    if detail.hasAddress {
                        Button {
                            copyAddress(detail.address)
                        } label: {
                            Image(systemName: "doc.on.doc")
                                .dishFont(.caption)
                                .foregroundColor(DishTheme.muted)
                                .padding(DishSpace.s1)
                        }
                        .buttonStyle(DishWashButtonStyle())
                        .help(words.copyAddress)
                        .accessibilityLabel(words.copyAddress)
                    }
                }
                .draggable(detail.copyableText)
            }
            Spacer(minLength: 0)
            HStack(spacing: DishSpace.s3) {
                StatusDot(color: detail.statusTone)
                Text(detail.statusText)
                    .dishFont(.heading)
                    .foregroundColor(detail.statusTone)
                PcDetailLatencyLeaf(connectionId: detail.id, live: detail.live)
            }
        }
    }

    private func slotsCard(_ detail: PcDetailLoadedState) -> some View {
        VStack(alignment: .leading, spacing: DishSpace.s5) {
            SectionHeader(title: words.slotsUsed)
            SlotMeterView(
                yours: detail.yoursSlots,
                elsewhere: detail.elsewhereSlots,
                maxSlots: detail.maxSlots,
                accessibilityText: detail.slotsAccessibility
            )
            Text(detail.slotsSummary)
                .dishFont(.detail, tabular: true)
                .foregroundColor(DishTheme.muted)
            Divider().background(DishTheme.outline)
            SectionHeader(title: words.boundControllers)
            if detail.boundPads.isEmpty {
                Text(detail.emptyPadsNote)
                    .dishFont(.detail)
                    .foregroundColor(DishTheme.muted)
            } else {
                ForEach(detail.boundPads) { pad in
                    boundPadRow(pad)
                }
            }
        }
        .padding(DishSpace.s6)
        .background(RoundedRectangle(cornerRadius: DishSize.cardRadius, style: .continuous).fill(DishTheme.surface))
        .overlay(
            RoundedRectangle(cornerRadius: DishSize.cardRadius, style: .continuous)
                .strokeBorder(DishTheme.cardStroke, lineWidth: DishSize.hairline)
        )
    }

    private func boundPadRow(_ pad: PcDetailBoundPad) -> some View {
        Button {
            navigation.send(.push(.controller(slotId: pad.id)))
        } label: {
            HStack(spacing: DishSpace.s4) {
                Image(systemName: "gamecontroller.fill")
                    .foregroundColor(DishTheme.brandGlyph)
                VStack(alignment: .leading, spacing: DishSpace.s1) {
                    Text(pad.name)
                        .dishFont(.body)
                        .foregroundColor(DishTheme.onSurface)
                    Text(pad.emulatedAs)
                        .dishFont(.caption)
                        .foregroundColor(DishTheme.muted)
                }
                Spacer(minLength: 0)
                Text(pad.slotText)
                    .dishFont(.monoDetail, tabular: true)
                    .foregroundColor(DishTheme.muted)
            }
            .padding(DishSpace.s4)
        }
        .buttonStyle(DishWashButtonStyle())
    }

    private func capabilitiesCard(_ detail: PcDetailLoadedState) -> some View {
        VStack(alignment: .leading, spacing: DishSpace.s4) {
            SectionHeader(title: detail.capabilities.protocolText)
            detailRow(
                label: detail.capabilities.mouseControlLabel,
                value: detail.capabilities.mouseControlValue,
                tone: detail.capabilities.mouseControlTone
            )
            detailRow(
                label: detail.capabilities.hapticAudioLabel,
                value: detail.capabilities.hapticAudioValue,
                tone: detail.capabilities.hapticAudioTone
            )
        }
        .padding(DishSpace.s6)
        .background(RoundedRectangle(cornerRadius: DishSize.cardRadius, style: .continuous).fill(DishTheme.surface))
        .overlay(
            RoundedRectangle(cornerRadius: DishSize.cardRadius, style: .continuous)
                .strokeBorder(DishTheme.cardStroke, lineWidth: DishSize.hairline)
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

    private func actionsSection(_ detail: PcDetailLoadedState) -> some View {
        HStack(spacing: DishSpace.s4) {
            if let label = detail.primaryLabel {
                if detail.primaryProminent {
                    Button(label) { runPrimary(detail) }
                        .buttonStyle(.borderedProminent)
                        .tint(DishTheme.primary)
                        .buttonBorderShape(.roundedRectangle(radius: DishSize.tileRadius))
                } else {
                    Button(label) { runPrimary(detail) }
                        .buttonStyle(.bordered)
                        .buttonBorderShape(.roundedRectangle(radius: DishSize.tileRadius))
                }
            }
            if detail.canDisconnect {
                Button(detail.disconnectLabel) { model.disconnect(detail.id) }
                    .buttonStyle(.bordered)
                    .buttonBorderShape(.roundedRectangle(radius: DishSize.tileRadius))
            }
            Spacer(minLength: 0)
            if detail.isPaired {
                Button(detail.forgetLabel, role: .destructive) { showingForget = true }
                    .buttonStyle(.bordered)
                    .buttonBorderShape(.roundedRectangle(radius: DishSize.tileRadius))
            }
        }
    }

    private func detailRow(label: String, value: String, tone: Color) -> some View {
        HStack {
            Text(label)
                .dishFont(.detail)
                .foregroundColor(DishTheme.muted)
            Spacer(minLength: DishSpace.s4)
            Text(value)
                .dishFont(.body)
                .foregroundColor(tone)
        }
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
