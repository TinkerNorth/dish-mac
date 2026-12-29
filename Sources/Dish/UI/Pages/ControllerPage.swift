// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishEngine
import SwiftUI

/// Dedicated 100% immediate-apply Controller hardware settings page (D-88).
/// Zero Save button, zero leave guard: binding hand-off links straight into
/// `EditBindingPage`, while Input path, per-controller switches (including
/// per-controller Light bar), capabilities, and hardware tools apply immediately.
struct ControllerPage: View {

    @Environment(ControllersStore.self) var controllers
    @Environment(ConnectionsStore.self) var connections
    @Environment(SettingsStore.self) var settingsStore
    @Environment(NavigationStore.self) var navigation
    @Environment(DishNotificationCenter.self) var notifications

    let slotId: String

    @State private var pendingUnbind: UnbindConfirmation?
    @State private var forgetPresented = false
    private let words = L10n.app

    private var state: ControllerPageState {
        controllerPageState(
            ControllerDetailInputs(
                slotId: slotId,
                slots: controllers.slots,
                offlineSlots: controllers.offlineSlots,
                connections: connections.connections,
                facts: controllers.bindingPageFacts,
                micPermitted: controllers.micPermitted
            ),
            words: words
        )
    }

    private var unbindPresented: Binding<Bool> {
        Binding(get: { pendingUnbind != nil }, set: {
            if !$0 {
                pendingUnbind = nil
            }
        })
    }

    var body: some View {
        content(for: state)
            .onChange(of: controllers.bindingPageFacts.slotAliases) { _, aliases in syncTwinSlotId(aliases) }
            .onAppear {
                settingsStore.pageAppeared(.controller(slotId: slotId))
                syncTwinSlotId(controllers.bindingPageFacts.slotAliases)
            }
            .onDisappear { settingsStore.pageDisappeared(.controller(slotId: slotId)) }
    }

    @ViewBuilder
    private func content(for state: ControllerPageState) -> some View {
        switch state {
        case let .missing(title, message):
            EmptyStateCard(title: title, message: message)
                .dishReadingColumn()
                .frame(maxHeight: .infinity, alignment: .top)
        case let .loaded(detail):
            loadedBody(detail)
        }
    }

    private func loadedBody(_ detail: ControllerDetailLoadedState) -> some View {
        scrollContent(detail)
            .focusedSceneValue(\.focusedCardTarget, sceneTarget(for: detail))
            .confirmationDialog(unbindDialogTitle(pendingUnbind), isPresented: unbindPresented, titleVisibility: .visible) {
                if let unbind = pendingUnbind {
                    Button(unbind.confirm, role: .destructive) { confirmUnbind(unbind.slotId) }
                    Button(unbind.cancel, role: .cancel) { pendingUnbind = nil }
                }
            } message: {
                if let unbind = pendingUnbind {
                    Text(unbind.message)
                }
            }
            .confirmationDialog(
                forgetControllerDialogTitle(detail.forgetController),
                isPresented: $forgetPresented,
                titleVisibility: .visible
            ) {
                if let forget = detail.forgetController {
                    Button(forget.confirm, role: .destructive) { confirmForget(forget.slotId) }
                    Button(forget.cancel, role: .cancel) { forgetPresented = false }
                }
            } message: {
                if let forget = detail.forgetController {
                    Text(forget.message)
                }
            }
    }

    private func scrollContent(_ detail: ControllerDetailLoadedState) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: DishSpace.sectionGap) {
                ControllerIdentityHeader(name: detail.name, detailLine: detail.detailLine, batteryText: detail.batteryText)
                ControllerBindingHandOffCard(binding: detail.binding) {
                    navigation.send(.push(.editBinding(slotId: detail.id, preselectedConnectionId: nil)))
                }
                if let path = detail.path {
                    pathCard(path, slotId: detail.id, deviceKey: detail.helpSupportDeviceKey)
                }
                ForEach(detail.directOffers) { offer in
                    DirectOfferCard(
                        state: offer,
                        pick: { source, offerId in _ = controllers.pickInputPath(slotId: offerId, source) },
                        retry: controllers.retryDirectClaim
                    )
                }
                ThisControllerSection(
                    sectionTitle: detail.thisControllerTitle,
                    detail: detail,
                    setSwitch: { feature, on in controllers.setSlotSwitch(feature, on: on, slotId: detail.id) },
                    setTouchpad: { pick in controllers.setTouchpadPick(pick, slotId: detail.id) },
                    setLightbar: { mode in controllers.setSlotLightbarMode(mode, slotId: detail.id) },
                    goToSettings: { navigation.send(.select(.settings)) },
                    openDeadZones: { navigation.send(.push(.deadZones(slotId: detail.id))) },
                    openInspector: { navigation.send(.push(.inspector(slotId: detail.id))) },
                    openCheckButtons: { navigation.send(.push(.checkButtons(slotId: detail.id))) },
                    openHelpSupport: { key in navigation.send(.push(.helpSupport(deviceKey: key))) },
                    requestForget: { forgetPresented = true }
                )
            }
            .dishReadingColumn()
            .padding(.bottom, DishSpace.page)
        }
    }

    private func pathCard(_ path: PadPathState, slotId: String, deviceKey: String?) -> some View {
        PadPathSection(
            state: path,
            actions: PadPathSection.Actions(
                check: { controllers.startInputCheck(slotId: slotId) },
                pick: { _ = controllers.pickInputPath(slotId: slotId, $0) },
                helpSupport: {
                    if let deviceKey {
                        navigation.send(.push(.helpSupport(deviceKey: deviceKey)))
                    }
                }
            )
        )
        .padding(DishSpace.s6)
        .background(RoundedRectangle(cornerRadius: DishSize.cardRadius, style: .continuous).fill(DishTheme.surface))
        .overlay(
            RoundedRectangle(cornerRadius: DishSize.cardRadius, style: .continuous)
                .strokeBorder(DishTheme.cardStroke, lineWidth: DishSize.hairline)
        )
    }

    private func syncTwinSlotId(_ aliases: [String: String]) {
        let resolved = resolveAliasChain(slotId, aliases: aliases)
        if resolved != slotId {
            navigation.send(.rebindSlotId(from: slotId, to: resolved))
        }
    }

    private func confirmUnbind(_ slotId: String) {
        pendingUnbind = nil
        controllers.unbind(slotId: slotId)
    }

    private func confirmForget(_ slotId: String) {
        forgetPresented = false
        controllers.forgetController(slotId: slotId)
        navigation.send(.pop)
    }

    private func requestUnbind(_ detail: ControllerDetailLoadedState) {
        if detail.binding.isStreaming {
            pendingUnbind = unbindConfirmation(
                slotId: detail.id,
                controllerName: detail.name,
                pcName: detail.binding.destinationName,
                words: words
            )
            return
        }
        let previousConnection = detail.binding.boundConnectionId
        controllers.unbind(slotId: detail.id)
        if let previousConnection, detail.isConnected {
            let undo = DishNotification.Action(label: words.undo) {
                controllers.undoUnbindAndBind(slotId: detail.id, connectionId: previousConnection)
            }
            notifications.info(title: words.unboundToast(detail.name), action: undo, key: "unbind.\(detail.id)")
        }
    }

    private func sceneTarget(for detail: ControllerDetailLoadedState) -> FocusedCardTarget {
        let groups = controllerCardCommandGroups(detail.commandSpec, words: words)
        return FocusedCardTarget(
            id: detail.id,
            kind: .controller,
            groups: groups,
            canOpen: false,
            copyableText: detail.name
        ) { command in
            switch command {
            case .switchToDirect: _ = controllers.pickInputPath(slotId: detail.id, .direct)
            case .bind, .openBinding: navigation.send(.push(.editBinding(slotId: detail.id, preselectedConnectionId: nil)))
            case .unbind: requestUnbind(detail)
            default: break
            }
        }
    }
}
