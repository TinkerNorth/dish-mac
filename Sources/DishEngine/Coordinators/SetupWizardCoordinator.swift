// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore

/// Layer-3 non-`@Observable` coordinator driving the guided Setup wizard state machine.
@MainActor
package final class SetupWizardCoordinator {

    private let input: GameControllerInput
    private let hub: ConnectionHub
    private let connectionsStore: ConnectionsStore

    var setupState: SetupWizardState? {
        didSet {
            if connectionsStore.setupPageFacts.setup != setupState {
                connectionsStore.setupPageFacts.setup = setupState
            }
        }
    }

    var onCurrentChoice: (String) -> BindingChoice = { _ in BindingChoice() }
    var onAdoptBindingDraft: (BindingDraft?) -> Void = { _ in }
    var onCloseBindingDraft: (Bool) -> Void = { _ in }
    var onApplyBinding: (BindingDraft) -> Void = { _ in }
    var onScanIfPrimed: () -> Void = {}
    var onEndPairingOnLeave: () -> Void = {}
    var onUpdateSetupSurfaces: (SetupStep?) -> Void = { _ in }

    init(
        input: GameControllerInput,
        hub: ConnectionHub,
        connectionsStore: ConnectionsStore
    ) {
        self.input = input
        self.hub = hub
        self.connectionsStore = connectionsStore
    }

    package func startSetup(seed slotId: String?) {
        onCloseBindingDraft(true)
        let seed = slotId.flatMap(setupDraft)
        let state = SetupWizardState(seed: seed, hostKind: seed.flatMap { hostKind(of: $0) })
        setupState = state
        onAdoptBindingDraft(seed)
        followSetup(padIds: input.slots.map(\.id), rows: hub.connections)
        onUpdateSetupSurfaces(state.step)
    }

    package func endSetup() {
        setupState = nil
        onCloseBindingDraft(false)
        onEndPairingOnLeave()
        onUpdateSetupSurfaces(nil)
    }

    package func pickSetupPad(_ slotId: String) {
        guard let draft = setupDraft(slotId) else { return }
        sendSetup(.pickPad(draft, hostKind: hostKind(of: draft)))
    }

    package func pickSetupDestination(_ connectionId: String) {
        let kind: SetupHostKind = ConnectionHub.isMoonlight(connectionId) ? .moonlight : .satellite
        sendSetup(.pickDestination(connectionId, kind))
    }

    package func editSetup(_ event: BindingDraftEvent) {
        sendSetup(.edit(event))
    }

    package func setupNext() {
        sendSetup(.next)
    }

    package func setupBack() {
        sendSetup(.back)
    }

    @discardableResult
    package func trySetupStepBack() -> Bool {
        guard let setup = setupState, setup.canGoBack else { return false }
        setupBack()
        return true
    }

    package func startSetupOver() {
        sendSetup(.startOver)
    }

    func markSetupApplied() {
        guard setupState != nil else { return }
        sendSetup(.applied)
    }

    func migrateOpenDraft(from oldSlotId: String, to newSlotId: String) {
        if let setup = setupState, let setupDraft = setup.draft, setupDraft.slotId == oldSlotId {
            setupState = setup.replacingDraftSlotId(newSlotId)
        }
    }

    func followSetup(padIds: [String], rows: [ConnectionSummary]) {
        guard let draft = setupState?.draft else { return }
        sendSetup(.padPresent(padIds.contains(draft.slotId)))
        guard let chosen = rows.first(where: { $0.id == draft.current.connectionId }) else { return }
        sendSetup(.hostLive(sessionIsUp(chosen.live)))
    }

    func sendSetup(_ event: SetupWizardEvent) {
        guard let state = setupState else { return }
        let step = reduceSetup(state, event)
        commitSetup(step.state)
        step.effects.forEach(runSetupEffect)
    }

    private func commitSetup(_ state: SetupWizardState) {
        guard state != setupState else { return }
        let draftMoved = state.draft != setupState?.draft
        let stepChanged = state.step != setupState?.step
        setupState = state
        if draftMoved {
            onAdoptBindingDraft(state.draft)
        }
        if stepChanged {
            onUpdateSetupSurfaces(state.step)
        }
    }

    private func runSetupEffect(_ effect: SetupWizardEffect) {
        switch effect {
        case .scan: onScanIfPrimed()
        case let .apply(draft): onApplyBinding(draft)
        }
    }

    private func setupDraft(_ slotId: String) -> BindingDraft? {
        guard input.slots.contains(where: { $0.id == slotId }) else { return nil }
        return BindingDraft(slotId: slotId, original: onCurrentChoice(slotId))
    }

    private func hostKind(of draft: BindingDraft) -> SetupHostKind? {
        draft.current.connectionId.map { ConnectionHub.isMoonlight($0) ? .moonlight : .satellite }
    }
}
