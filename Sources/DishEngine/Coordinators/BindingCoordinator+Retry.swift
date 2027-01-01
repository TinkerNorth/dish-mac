// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore

/// Rollback, retry, standing-binding memory, and candidate-slot helpers on `BindingCoordinator`.
extension BindingCoordinator {

    package func retryBinding(slotId: String, connectionId: String) {
        let resolved = resolveCurrentSlotId(slotId)
        guard let failed = controllersStore.bindingFacts.rejected[resolved],
              failed.connectionId == connectionId,
              runtime.hub.bindings[resolved] == nil,
              let destination = runtime.hub.summary(connectionId),
              runtime.input.slot(id: resolved) != nil else
        {
            return
        }
        if destination.live.needsPairing {
            hooks.onPairConnection(connectionId)
            return
        }
        let original = currentChoice(resolved)
        let retry = BindingDraft(slotId: resolved, original: original, initial: failed.retryChoice(original))
        applyBinding(retry)
    }

    func currentChoice(_ slotId: String) -> BindingChoice {
        let resolvedId = resolveCurrentSlotId(slotId)
        let switches = runtime.prefs.slots.preferences(for: resolvedId)
        let standing = runtime.hub.rememberedBinding(for: resolvedId)
        let connectionId = runtime.hub.bindings[resolvedId] ?? standing?.connectionId
        let type = connectionId.flatMap { runtime.wifi.typeOverrides.typeFor(SlotKey(connectionId: $0, slotId: resolvedId)) }
            ?? standing?.emulatedType
        return BindingChoice(
            connectionId: connectionId,
            emulatedType: type,
            motion: switches.motion,
            rumble: switches.rumble,
            touchpad: switches.touchpad,
            mic: switches.mic,
            speaker: switches.speaker
        )
    }

    func smartInitialChoice(
        for original: BindingChoice,
        slotId: String,
        preselectedConnectionId: String?,
        allowPreselect: Bool
    ) -> BindingChoice {
        if let preselectedConnectionId {
            var seeded = original
            seeded.connectionId = preselectedConnectionId
            seeded.emulatedType = rememberedEmulateType(connectionId: preselectedConnectionId, slotId: slotId)
            return seeded
        }
        guard allowPreselect else { return original }
        if let refused = controllersStore.bindingFacts.rejected[slotId] {
            return refused.retryChoice(original)
        }
        guard original.connectionId == nil else { return original }
        let candidates = connectionsStore.connections.filter { conn in
            (conn.live == .connected || conn.live == .ready) && destinationHasRoom(conn, for: slotId)
        }
        guard candidates.count == 1, let single = candidates.first else { return original }
        var preselected = original
        preselected.connectionId = single.id
        preselected.emulatedType = rememberedEmulateType(connectionId: single.id, slotId: slotId)
        return preselected
    }

    func rememberedEmulateType(connectionId: String, slotId: String) -> Int? {
        let key = SlotKey(connectionId: connectionId, slotId: slotId)
        return state.lastUsedEmulateTypes[key] ?? runtime.wifi.typeOverrides.typeFor(key)
    }

    func refreshCandidate(slots: [ControllerSlot]) {
        guard let draft = controllersStore.bindingFacts.draft else {
            controllersStore.bindingFacts.candidate = nil
            return
        }
        let resolved = resolveCurrentSlotId(draft.slotId)
        if let pad = runtime.input.slot(id: resolved) {
            controllersStore.bindingFacts.candidate = candidateSlot(pad, draft.current, slots: slots)
            return
        }
        if let offline = controllersStore.offlineSlots.first(where: { $0.id == resolved }) {
            controllersStore.bindingFacts.candidate = offlineCandidateSlot(offline, draft.current)
            return
        }
        controllersStore.bindingFacts.candidate = nil
    }

    func write(_ choice: BindingChoice, slotId: String) {
        writeSwitches(choice, slotId: slotId)
        guard let connectionId = choice.connectionId else { return removeBinding(slotId: slotId) }
        let key = SlotKey(connectionId: connectionId, slotId: slotId)
        writeType(choice.emulatedType, key: key)
        if let type = choice.emulatedType {
            state.lastUsedEmulateTypes[key] = type
        }
        if runtime.hub.bindings[slotId] == connectionId {
            setEmulatedType(slotId: slotId, type: choice.emulatedType)
        } else {
            bind(slotId: slotId, connectionId: connectionId)
        }
    }

    func writeSwitches(_ choice: BindingChoice, slotId: String) {
        runtime.prefs.slots.setMotion(choice.motion, for: slotId)
        runtime.prefs.slots.setRumble(choice.rumble, for: slotId)
        runtime.prefs.slots.setTouchpadPick(choice.touchpad, for: slotId)
        runtime.prefs.slots.setMic(choice.mic, for: slotId)
        if choice.mic {
            runtime.audio.requestMicrophoneLeave()
        }
        runtime.prefs.slots.setSpeaker(choice.speaker, for: slotId)
    }

    func writeType(_ type: Int?, key: SlotKey) {
        guard let type else { return runtime.wifi.typeOverrides.clear(key) }
        runtime.wifi.typeOverrides.setType(type, for: key)
    }

    func removeBinding(slotId: String) {
        runtime.hub.unbind(slotId: slotId)
        hooks.onRefreshOfflineSlots()
    }

    func clearUnboundDraft(slotId: String) {
        controllersStore.bindingFacts.rejected[slotId] = nil
        let applying = applyInFlight(controllersStore.bindingFacts.progress)
        if let replaced = controllersStore.bindingFacts.replaced, resolveCurrentSlotId(replaced.slotId) == slotId {
            stopApplyWatch()
            restoreType(replaced, slotId: slotId)
            controllersStore.bindingFacts.replaced = nil
            controllersStore.bindingFacts.progress = .idle
        }
        guard let draft = controllersStore.bindingFacts.draft,
              resolveCurrentSlotId(draft.slotId) == slotId,
              controllersStore.bindingFacts.replaced == nil else
        {
            syncBindingPageFacts()
            return
        }
        if let setup = connectionsStore.setupPageFacts.setup, !setup.applied, !applying {
            syncBindingPageFacts()
            return
        }
        controllersStore.bindingFacts.progress = .idle
        if hooks.onSetupActive() {
            hooks.onSetupRestartSeed(slotId)
        } else {
            resetBindingDraft(slotId: slotId, allowPreselect: false)
        }
    }

    func clearForgottenBinding(_ id: String) {
        controllersStore.bindingFacts.rejected = controllersStore.bindingFacts.rejected.filter { $0.value.connectionId != id }
        if let pending = controllersStore.bindingFacts.replaced, pending.submitted.connectionId == id {
            clearUnboundDraft(slotId: resolveCurrentSlotId(pending.slotId))
        } else if let draft = controllersStore.bindingFacts.draft, draft.current.connectionId == id {
            clearUnboundDraft(slotId: resolveCurrentSlotId(draft.slotId))
        }
        state.lastUsedEmulateTypes = state.lastUsedEmulateTypes.filter { $0.key.connectionId != id }
        syncBindingPageFacts()
    }

    func stopApplyWatch() {
        hooks.onStopApplyWatch()
        state.applyResendTask?.cancel()
        state.applyResendTask = nil
    }

    func applyPath(_ connectionId: String) -> ApplyPath {
        guard !ConnectionHub.isMoonlight(connectionId) else { return .durable }
        return sessionIsUp(runtime.hub.summary(connectionId)?.live) ? .hostLive : .waitingForLink
    }

    func follow(_ path: ApplyPath, slotId: String, connectionId: String, boundHere: Bool) {
        switch path {
        case .durable: return
        case .hostLive: resendWhereBound(slotId, on: connectionId, boundHere: boundHere)
        case .waitingForLink:
            if runtime.hub.summary(connectionId)?.live != .connecting {
                hooks.onReconnect(connectionId)
            }
        }
        hooks.onStartApplyWatch(slotId, connectionId) { [weak self] event in
            self?.advanceApply(event)
        }
    }

    func advanceApply(_ event: ApplyEvent) {
        let before = controllersStore.bindingFacts.progress
        let next = reduceApply(before, event)
        if controllersStore.bindingFacts.progress != next {
            controllersStore.bindingFacts.progress = next
        }
        let ended = applyInFlight(before) && !applyInFlight(next)
        if ended {
            stopApplyWatch()
            if next == .failed(.rejected), let replaced = controllersStore.bindingFacts.replaced {
                restoreBinding(replaced, cancelled: false)
            }
        }
        let landed = next == .done && before != .done
        if landed, let replaced = controllersStore.bindingFacts.replaced,
           controllersStore.bindingFacts.draft?.slotId == resolveCurrentSlotId(replaced.slotId)
        {
            if let draft = controllersStore.bindingFacts.draft {
                controllersStore.bindingFacts.draft = reduce(draft, .applied)
            }
            hooks.onSetupApplied()
        }
        if ended || landed {
            controllersStore.bindingFacts.replaced = nil
        }
        syncBindingPageFacts()
    }

    func settleEndedApply() {
        guard !applyInFlight(controllersStore.bindingFacts.progress) else { return }
        if controllersStore.bindingFacts.progress != .idle {
            controllersStore.bindingFacts.progress = .idle
        }
    }

    func captureBindingRollback(_ key: SlotKey, choice: BindingChoice) -> BindingRollback {
        let catalog = runtime.wifi.catalogs[key.connectionId]
        let family = runtime.input.slot(id: key.slotId)?.family ?? .other
        let type = emulatedControllerType(override: choice.emulatedType, catalog: catalog, family: family)
        let emulation = SlotEmulation(type: type, isOverride: choice.emulatedType != nil, offered: offerableTypes(in: catalog))
        return BindingRollback(
            slotId: key.slotId,
            original: currentChoice(key.slotId),
            wasBound: runtime.hub.bindings[key.slotId] != nil,
            previousOverride: runtime.wifi.typeOverrides.typeFor(key),
            previousLastUsed: state.lastUsedEmulateTypes[key],
            submitted: BindingTarget(connectionId: key.connectionId, emulation: emulation)
        )
    }

    func restoreType(_ rollback: BindingRollback, slotId: String) {
        let key = SlotKey(connectionId: rollback.submitted.connectionId, slotId: slotId)
        writeType(rollback.previousOverride, key: key)
        state.lastUsedEmulateTypes[key] = rollback.previousLastUsed
    }

    func restoreBinding(_ rollback: BindingRollback, cancelled: Bool) {
        let slotId = resolveCurrentSlotId(rollback.slotId)
        restoreType(rollback, slotId: slotId)
        if cancelled, rollback.wasBound, let previous = rollback.original.connectionId, runtime.hub.summary(previous) != nil {
            write(rollback.original, slotId: slotId)
            return
        }
        if cancelled {
            removeBinding(slotId: slotId)
        } else {
            controllersStore.bindingFacts.rejected[slotId] = rollback.submitted
        }
        writeSwitches(rollback.original, slotId: slotId)
        restoreStandingChoice(rollback.original, slotId: slotId)
    }

    func restoreStandingBindings() {
        let due = runtime.hub.takeDueStandingBindings(
            present: Set(runtime.input.slots.map(\.id)),
            satellites: Set(runtime.wifi.connections.keys),
            hosts: Set(runtime.moonlight.rememberedHosts.map(\.id))
        )
        for standing in due {
            let key = SlotKey(connectionId: standing.connectionId, slotId: standing.slotId)
            if let type = standing.emulatedType {
                runtime.wifi.typeOverrides.setType(type, for: key)
            }
            bind(slotId: standing.slotId, connectionId: standing.connectionId)
        }
    }

    func bindingSlotsChanged(_ slots: [ControllerSlot]) {
        if !controllersStore.bindingFacts.rejected.isEmpty, !runtime.input.isInSlotBatch {
            let present = Set(slots.map(\.id))
            let remaining = controllersStore.bindingFacts.rejected.filter { present.contains($0.key) }
            if remaining.count != controllersStore.bindingFacts.rejected.count {
                controllersStore.bindingFacts.rejected = remaining
            }
        }
        refreshCandidate(slots: slots)
        syncBindingPageFacts()
    }

    func syncImmediateSwitchesToDraft(slotId: String) {
        guard !hooks.onSetupActive(),
              let draft = controllersStore.bindingFacts.draft,
              resolveCurrentSlotId(draft.slotId) == slotId else
        {
            return
        }
        let switches = runtime.prefs.slots.preferences(for: slotId)
        controllersStore.bindingFacts.draft = draft.syncingSwitches(
            motion: switches.motion,
            rumble: switches.rumble,
            touchpad: switches.touchpad,
            mic: switches.mic,
            speaker: switches.speaker
        )
        refreshCandidate(slots: controllersStore.slots)
        syncBindingPageFacts()
    }
}

private extension BindingCoordinator {

    func destinationHasRoom(_ conn: ConnectionSummary, for slotId: String) -> Bool {
        conn.kind == .moonlight || conn.boundSlotIds.contains(slotId) || conn.boundSlotIds.count < conn.maxControllers
    }

    func resendWhereBound(_ slotId: String, on connectionId: String, boundHere: Bool) {
        state.applyResendTask?.cancel()
        state.applyResendTask = nil
        guard boundHere, let conn = runtime.wifi.get(connectionId) else { return }
        state.applyResendTask = Task { @MainActor [weak self] in
            guard let self else { return }
            await runtime.wifi.resendSlot(slotId, on: conn)
            if !Task.isCancelled {
                state.applyResendTask = nil
            }
        }
    }

    func restoreStandingChoice(_ previous: BindingChoice, slotId: String) {
        guard let id = previous.connectionId, runtime.hub.summary(id) != nil else {
            runtime.hub.forgetMemory(slotId: slotId)
            return
        }
        runtime.hub.restoreTried.insert(slotId)
        if ConnectionHub.isMoonlight(id) {
            runtime.hub.rememberOnHost(slotId: slotId, hostId: id, pick: previous.emulatedType)
        } else {
            runtime.hub.rememberOnSatellite(slotId: slotId, satelliteId: id, pick: previous.emulatedType)
        }
    }

    func candidateSlot(_ pad: GameControllerInput.Slot, _ choice: BindingChoice, slots: [ControllerSlot]) -> ControllerSlot {
        let listed = slots.first { $0.id == pad.id }
        var slot = ControllerSlot(id: pad.id, name: pad.name, capabilities: listed?.capabilities ?? pad.capabilities, family: pad.family)
        slot.battery = listed?.battery
        slot.audioRoute = listed?.audioRoute
        let storedLightbar = listed?.preferences.lightbar ?? runtime.prefs.slots.preferences(for: pad.id).lightbar
        slot.preferences = SlotPreferences(choice, lightbar: storedLightbar)
        guard let connectionId = choice.connectionId else { return slot }
        slot.boundConnectionId = connectionId
        slot.boundStatus = runtime.hub.summary(connectionId)
        attachBindingFacts(to: &slot, gc: pad, connectionId: connectionId, facts: candidateFacts(choice, slotId: pad.id))
        return slot
    }

    func offlineCandidateSlot(_ offline: ControllerSlot, _ choice: BindingChoice) -> ControllerSlot {
        var slot = offline
        slot.preferences = SlotPreferences(choice, lightbar: offline.preferences.lightbar)
        slot.boundConnectionId = choice.connectionId
        slot.boundStatus = choice.connectionId.flatMap { runtime.hub.summary($0) }
        if let connectionId = choice.connectionId {
            let synthetic = GameControllerInput.Slot(id: offline.id, name: offline.name)
            attachBindingFacts(to: &slot, gc: synthetic, connectionId: connectionId, facts: candidateFacts(choice, slotId: offline.id))
        }
        return slot
    }

    func candidateFacts(_ choice: BindingChoice, slotId: String) -> SlotFactsSnapshot {
        var facts = SlotFactsSnapshot()
        facts.catalogs = runtime.wifi.catalogs
        facts.probes = runtime.wifi.capabilities
        facts.motion = runtime.wifi.motionStatus.state
        facts.moonlightHostTypes = Dictionary(uniqueKeysWithValues: runtime.moonlight.rememberedHosts.map { ($0.id, $0.emulatedType) })
        if let connectionId = choice.connectionId, let type = choice.emulatedType {
            facts.overrides[SlotKey(connectionId: connectionId, slotId: slotId)] = type
        }
        return facts
    }
}
