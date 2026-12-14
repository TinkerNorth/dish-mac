// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishEngine
import SwiftUI

/// Moonlight hosts, pushed from Connections: GameStream hosts (Sunshine, Apollo,
/// Wolf) apart from the satellites. A row carries a trust word, never a liveness
/// light; the PIN the dish mints shows in the row that asked for it; the unified
/// Custom connection form opens inline at the top. Forget asks first.
struct MoonlightHostsPage: View {

    @Environment(AppModel.self) var model
    @State private var addingCustom = false

    private var state: MoonlightHostsPageState {
        let inputs = MoonlightHostsInputs(
            connections: model.connections,
            slots: model.slots,
            facts: model.connectionsFacts,
            pin: model.moonlightPin
        )
        return moonlightHostsPageState(inputs)
    }

    var body: some View {
        let state = state
        ScrollView {
            LazyVStack(alignment: .leading, spacing: DishSpace.s8) {
                ScanHeader(
                    title: state.foundTitle,
                    scanTitle: state.scan.title,
                    scanEnabled: state.scan.enabled,
                    scanning: state.scan.showsBar,
                    statusLabel: state.scan.statusLabel,
                    scan: model.scanMoonlightHosts,
                    extra: ScanHeader.Extra(title: state.customConnectionTitle, action: openForm)
                )
                if addingCustom {
                    CustomConnectionFormCard(
                        initialIsMoonlight: true,
                        makeVisual: { isMoonlight, address, isSubmitting in
                            customConnectionKitVisual(isMoonlight: isMoonlight, draftAddress: address, isSubmitting: isSubmitting)
                        },
                        submit: { isMoonlight, address, udpPort in
                            await submitCustomConnectionForm(model, isMoonlight: isMoonlight, address: address, udpPort: udpPort)
                        },
                        onCancel: closeForm,
                        onSuccess: closeForm
                    )
                }
                MoonlightList(
                    state: state.list,
                    prime: model.primeLocalNetwork,
                    openCustom: openForm,
                    scan: model.scanMoonlightHosts
                )
            }
            .dishGridColumn()
            .padding(.bottom, DishSize.floatingClearance)
        }
        .forgetConfirmation(state.forget, confirm: model.confirmForget, cancel: model.cancelForget)
        .onAppear { model.pageAppeared(.moonlightHosts) }
        .onDisappear { model.pageDisappeared(.moonlightHosts) }
    }

    private func openForm() {
        addingCustom = true
    }

    private func closeForm() {
        addingCustom = false
    }
}

/// The hosts, or the sweep's empty states with their ways forward.
private struct MoonlightList: View {

    let state: MoonlightListState
    let prime: () -> Void
    let openCustom: () -> Void
    let scan: () -> Void

    var body: some View {
        switch state {
        case let .priming(card):
            PrimingCard(state: card, prime: prime, custom: openCustom)
        case let .looking(looking):
            LookingCard(state: looking, custom: openCustom, scan: scan)
        case let .nothing(nothing):
            NothingFoundCard(state: nothing, secondary: scan, custom: openCustom)
        case let .rows(rows):
            ForEach(rows) { row in
                MoonlightHostRow(state: row)
            }
        }
    }
}
