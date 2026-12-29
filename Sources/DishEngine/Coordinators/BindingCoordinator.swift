// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore

/// Consolidated mutable binding/slot tracking state kept inside one value struct so
/// `BindingCoordinator` stays well within cross-extension mutability limits (`<= 4`).
struct BindingCoordinatorState {
    var boundPreferences: [String: SlotPreferences] = [:]
    var slotAliases: [String: String] = [:]
    var slotIdentities: [String: LogicalPadIdentity] = [:]
    var lastUsedEmulateTypes: [SlotKey: Int] = [:]
    var bindingDraftAppearDepth = 0
    var applyResendTask: Task<Void, Never>?
}

/// Consolidated cross-coordinator callbacks for `BindingCoordinator`.
struct BindingCoordinatorHooks {
    var onStartApplyWatch: (String, String, @escaping (ApplyEvent) -> Void) -> Void = { _, _, _ in }
    var onStopApplyWatch: () -> Void = {}
    var onBoundPreferencesChanged: ([String: SlotPreferences]) -> Void = { _ in }
    var onSlotsChanged: ([ControllerSlot]) -> Void = { _ in }
    var onRefreshOfflineSlots: () -> Void = {}
    var onReconnect: (String) -> Void = { _ in }
    var onPairConnection: (String) -> Void = { _ in }
    var onSetupActive: () -> Bool = { false }
    var onSetupApplied: () -> Void = {}
    var onSetupRestartSeed: (String) -> Void = { _ in }
    var onSetupMigrateDraft: (String, String) -> Void = { _, _ in }
}

/// Layer-3 non-`@Observable` coordinator owning binding drafts, transactional
/// apply/cancel/rollback/retry, per-controller switches, dead zones, and input-path intents.
@MainActor
package final class BindingCoordinator {

    let runtime: EngineRuntime
    let controllersStore: ControllersStore
    let connectionsStore: ConnectionsStore
    var state = BindingCoordinatorState()
    var hooks = BindingCoordinatorHooks()

    init(
        runtime: EngineRuntime,
        controllersStore: ControllersStore,
        connectionsStore: ConnectionsStore
    ) {
        self.runtime = runtime
        self.controllersStore = controllersStore
        self.connectionsStore = connectionsStore
    }

    package func resolveCurrentSlotId(_ slotId: String) -> String {
        if controllersStore.slots.contains(where: { $0.id == slotId }) || runtime.input.slot(id: slotId) != nil {
            return slotId
        }

        var current = slotId
        var seen: Set = [current]
        while let next = state.slotAliases[current], seen.insert(next).inserted {
            current = next
            if controllersStore.slots.contains(where: { $0.id == current }) || runtime.input.slot(id: current) != nil {
                return current
            }
        }
        return current
    }

    func openBindingDraft(
        slotId: String,
        preselectedConnectionId: String? = nil,
        allowPreselect: Bool = true
    ) {
        let resolvedId = resolveCurrentSlotId(slotId)
        if preselectedConnectionId == nil,
           allowPreselect,
           let existing = controllersStore.bindingFacts.draft,
           resolveCurrentSlotId(existing.slotId) == resolvedId
        {
            refreshCandidate(slots: controllersStore.slots)
            return
        }
        state.bindingDraftAppearDepth += 1
        resetBindingDraft(
            slotId: resolvedId,
            preselectedConnectionId: preselectedConnectionId,
            allowPreselect: allowPreselect
        )
    }

    func resetBindingDraft(
        slotId: String,
        preselectedConnectionId: String? = nil,
        allowPreselect: Bool
    ) {
        let original = currentChoice(slotId)
        let initial = smartInitialChoice(
            for: original,
            slotId: slotId,
            preselectedConnectionId: preselectedConnectionId,
            allowPreselect: allowPreselect
        )
        controllersStore.bindingFacts.draft = BindingDraft(slotId: slotId, original: original, initial: initial)
        settleEndedApply()
        refreshCandidate(slots: controllersStore.slots)
        syncBindingPageFacts()
    }

    func adoptBindingDraft(_ draft: BindingDraft?) {
        controllersStore.bindingFacts.draft = draft
        refreshCandidate(slots: controllersStore.slots)
        syncBindingPageFacts()
    }

    func closeBindingDraft(force: Bool = false) {
        if force {
            state.bindingDraftAppearDepth = 0
        } else {
            state.bindingDraftAppearDepth = max(0, state.bindingDraftAppearDepth - 1)
            guard state.bindingDraftAppearDepth == 0 else { return }
        }
        controllersStore.bindingFacts.draft = nil
        controllersStore.bindingFacts.candidate = nil
        settleEndedApply()
        syncBindingPageFacts()
    }

    package func editBinding(_ event: BindingDraftEvent) {
        guard let draft = controllersStore.bindingFacts.draft else { return }
        var next = reduce(draft, event)
        if case let .chooseDestination(connectionId) = event,
           let remembered = rememberedEmulateType(connectionId: connectionId, slotId: draft.slotId)
        {
            next = reduce(next, .chooseType(remembered))
        }
        controllersStore.bindingFacts.draft = next
        refreshCandidate(slots: controllersStore.slots)
        syncBindingPageFacts()
    }

    package func applyBinding(_ draft: BindingDraft) {
        let resolvedId = resolveCurrentSlotId(draft.slotId)
        let resolvedDraft = draft.replacingSlotId(resolvedId)
        guard canApply(resolvedDraft), let connectionId = resolvedDraft.current.connectionId,
              !applyInFlight(controllersStore.bindingFacts.progress) else
        {
            return
        }
        guard runtime.input.currentSlots.contains(where: { $0.id == resolvedId }) else {
            return advanceApply(.padGone)
        }

        let path = applyPath(connectionId)
        let boundHere = runtime.hub.bindings[resolvedId] == connectionId
        let key = SlotKey(connectionId: connectionId, slotId: resolvedId)
        controllersStore.bindingFacts.replaced = captureBindingRollback(key, choice: resolvedDraft.current)
        controllersStore.bindingFacts.rejected[resolvedId] = nil
        write(resolvedDraft.current, slotId: resolvedId)
        advanceApply(.started(path))
        guard runtime.hub.bindings[resolvedId] == connectionId else { return advanceApply(.hostRejected) }
        follow(path, slotId: resolvedId, connectionId: connectionId, boundHere: boundHere)
    }

    package func cancelApply() {
        guard applyCancellable(controllersStore.bindingFacts.progress),
              let replaced = controllersStore.bindingFacts.replaced else
        {
            return
        }
        stopApplyWatch()
        restoreBinding(replaced, cancelled: true)
        advanceApply(.cancelled)
    }

    package func dismissApply() {
        advanceApply(.dismissed)
    }

    package func unbindFromDraft() {
        guard let rawSlotId = controllersStore.bindingFacts.draft?.slotId else { return }
        unbind(slotId: rawSlotId)
    }

    package func bind(slotId: String, connectionId: String) {
        let resolvedId = resolveCurrentSlotId(slotId)
        let pad = runtime.input.slot(id: resolvedId)
        let capabilities = (pad?.capabilities ?? .none).withAudio(runtime.audio.routes.state[resolvedId]?.function)
        if runtime.hub.bind(slotId: resolvedId, connectionId: connectionId, capabilities: capabilities, family: pad?.family ?? .other) {
            controllersStore.bindingFacts.rejected[resolvedId] = nil
            syncBindingPageFacts()
        }
    }

    package func undoUnbindAndBind(slotId: String, connectionId: String) {
        let resolvedId = resolveCurrentSlotId(slotId)
        bind(slotId: resolvedId, connectionId: connectionId)
        if !hooks.onSetupActive(), state.bindingDraftAppearDepth > 0,
           let draft = controllersStore.bindingFacts.draft, resolveCurrentSlotId(draft.slotId) == resolvedId
        {
            resetBindingDraft(slotId: resolvedId, allowPreselect: false)
        }
    }

    package func unbind(slotId: String) {
        let resolvedId = resolveCurrentSlotId(slotId)
        removeBinding(slotId: resolvedId)
        clearUnboundDraft(slotId: resolvedId)
    }

    package func forgetController(slotId: String) {
        let resolvedId = resolveCurrentSlotId(slotId)
        unbind(slotId: resolvedId)
        runtime.prefs.slots.forget(resolvedId)
        runtime.prefs.deadzones.reset(resolvedId)
        runtime.audio.mutes.setMuted(false, for: resolvedId)
        hooks.onRefreshOfflineSlots()
    }

    package func setSlotSwitch(_ feature: SlotSwitch, on: Bool, slotId: String) {
        let resolvedId = resolveCurrentSlotId(slotId)
        switch feature {
        case .motion: runtime.prefs.slots.setMotion(on, for: resolvedId)
        case .rumble: runtime.prefs.slots.setRumble(on, for: resolvedId)
        case .touchpad: runtime.prefs.slots.setTouchpad(on, for: resolvedId)
        case .lightbar: runtime.prefs.slots.setLightbar(on, for: resolvedId)
        case .mic:
            runtime.prefs.slots.setMic(on, for: resolvedId)
            if on {
                runtime.audio.requestMicrophoneLeave()
            }
        case .speaker: runtime.prefs.slots.setSpeaker(on, for: resolvedId)
        }
        syncImmediateSwitchesToDraft(slotId: resolvedId)
    }

    package func setSlotLightbarMode(_ mode: LightbarMode, slotId: String) {
        setSlotSwitch(.lightbar, on: mode == .followGame, slotId: slotId)
    }

    package func setTouchpadPick(_ pick: TouchpadPick, slotId: String) {
        let resolvedId = resolveCurrentSlotId(slotId)
        runtime.prefs.slots.setTouchpadPick(pick, for: resolvedId)
        syncImmediateSwitchesToDraft(slotId: resolvedId)
    }

    package func setMicMuted(_ muted: Bool, slotId: String) {
        runtime.audio.mutes.setMuted(muted, for: resolveCurrentSlotId(slotId))
    }

    package func toggleAllMics() {
        runtime.audio.toggleAllMics()
    }

    package func setEmulatedType(slotId: String, type: Int?) {
        let resolvedId = resolveCurrentSlotId(slotId)
        let pad = runtime.input.slot(id: resolvedId)
        if let cid = runtime.hub.bindings[resolvedId] {
            let key = SlotKey(connectionId: cid, slotId: resolvedId)
            if let type {
                state.lastUsedEmulateTypes[key] = type
            } else {
                state.lastUsedEmulateTypes.removeValue(forKey: key)
            }
            syncBindingPageFacts()
        }
        runtime.hub.setEmulatedType(slotId: resolvedId, type: type, family: pad?.family ?? .other)
    }

    package func setStickDeadzone(percent: Int, slotId: String) {
        let resolvedId = resolveCurrentSlotId(slotId)
        runtime.prefs.deadzones.setZones(runtime.prefs.deadzones.zones(for: resolvedId).withStickPercent(percent), for: resolvedId)
    }

    package func setTriggerDeadzone(percent: Int, slotId: String) {
        let resolvedId = resolveCurrentSlotId(slotId)
        runtime.prefs.deadzones.setZones(runtime.prefs.deadzones.zones(for: resolvedId).withTriggerPercent(percent), for: resolvedId)
    }

    package func resetDeadzones(slotId: String) {
        runtime.prefs.deadzones.reset(resolveCurrentSlotId(slotId))
    }

    package func startInputCheck(slotId: String) {
        runtime.input.paths.startCheck(slotId: resolveCurrentSlotId(slotId))
    }

    @discardableResult
    package func pickInputPath(slotId: String, _ source: InputSource) -> Bool {
        runtime.input.paths.pick(slotId: resolveCurrentSlotId(slotId), source)
    }

    package func retryDirectClaim(slotId: String) {
        runtime.input.paths.retryClaim(slotId: resolveCurrentSlotId(slotId))
    }

    func syncBindingPageFacts() {
        let grid = controllersStore.gridFacts
        let next = BindingPageFacts(
            binding: controllersStore.bindingFacts,
            forwarding: grid.forwarding,
            inputPaths: grid.inputPaths,
            directOffers: grid.directOffers,
            controllerRegistering: grid.controllerRegistering,
            deadzones: controllersStore.detail.deadzones,
            slotAliases: state.slotAliases,
            lastUsedEmulateTypes: state.lastUsedEmulateTypes
        )
        if controllersStore.bindingPageFacts != next {
            controllersStore.bindingPageFacts = next
        }
        if connectionsStore.setupPageFacts.binding != controllersStore.bindingFacts {
            connectionsStore.setupPageFacts.binding = controllersStore.bindingFacts
        }
    }
}
