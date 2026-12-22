// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Combine
import DishCore
import Foundation

/// What the Configure binding page draws: the draft it edits, the pad as
/// the draft would bind it (what the type picker and the "What carries"
/// table read), and the one apply's progress.
package struct BindingFacts: Equatable {
    package var draft: BindingDraft?
    package var candidate: ControllerSlot?
    package var progress = ApplyProgress.idle
    package internal(set) var rejected: [String: BindingTarget] = [:]
    var replaced: BindingRollback?

    package init() {}
}

/// The Configure binding page's intents: every edit lands in the draft, and
/// the one apply writes the binding, the type and the switches together,
/// then follows the host until it carries the pad, refuses it, or the
/// budget runs out. A Moonlight binding is a durable intent and is done at
/// once; a satellite without a session is reached for and may be cancelled
/// back to what was there until its link comes up.
package extension AppModel {

    internal func observeBindingFacts() {
        slotsSubject
            .sink { [weak self] slots in self?.bindingSlotsChanged(slots) }
            .store(in: &cancellables)
    }

    internal func openBindingDraft(
        slotId: String,
        preselectedConnectionId: String? = nil,
        allowPreselect: Bool = true
    ) {
        let resolvedId = resolveCurrentSlotId(slotId)
        if preselectedConnectionId == nil,
           allowPreselect,
           let existing = bindingFacts.draft,
           resolveCurrentSlotId(existing.slotId) == resolvedId
        {
            refreshCandidate(slots: slots)
            return
        }
        bindingDraftAppearDepth += 1
        resetBindingDraft(
            slotId: resolvedId,
            preselectedConnectionId: preselectedConnectionId,
            allowPreselect: allowPreselect
        )
    }

    internal func resetBindingDraft(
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
        bindingFacts.draft = BindingDraft(slotId: slotId, original: original, initial: initial)
        settleEndedApply()
        refreshCandidate(slots: slots)
    }

    /// Another page's draft becomes the one the candidate and the apply read.
    internal func adoptBindingDraft(_ draft: BindingDraft?) {
        bindingFacts.draft = draft
        refreshCandidate(slots: slots)
    }

    internal func closeBindingDraft(force: Bool = false) {
        if force {
            bindingDraftAppearDepth = 0
        } else {
            bindingDraftAppearDepth = max(0, bindingDraftAppearDepth - 1)
            guard bindingDraftAppearDepth == 0 else { return }
        }
        bindingFacts.draft = nil
        bindingFacts.candidate = nil
        settleEndedApply()
    }

    func editBinding(_ event: BindingDraftEvent) {
        guard let draft = bindingFacts.draft else { return }
        var next = reduce(draft, event)
        if case let .chooseDestination(connectionId) = event,
           let remembered = rememberedEmulateType(connectionId: connectionId, slotId: draft.slotId)
        {
            next = reduce(next, .chooseType(remembered))
        }
        bindingFacts.draft = next
        refreshCandidate(slots: slots)
    }

    func applyBinding(_ draft: BindingDraft) {
        let resolvedId = resolveCurrentSlotId(draft.slotId)
        let resolvedDraft = draft.replacingSlotId(resolvedId)
        guard canApply(resolvedDraft), let connectionId = resolvedDraft.current.connectionId,
              !applyInFlight(bindingFacts.progress) else { return }
        let attached = input.currentSlots.contains { $0.id == resolvedId }
        guard attached else { return advanceApply(.padGone) }
        let path = applyPath(connectionId)
        let boundHere = hub.bindings[resolvedId] == connectionId
        let key = SlotKey(connectionId: connectionId, slotId: resolvedId)
        bindingFacts.replaced = captureBindingRollback(key, choice: resolvedDraft.current)
        bindingFacts.rejected[resolvedId] = nil
        write(resolvedDraft.current, slotId: resolvedId)
        advanceApply(.started(path))
        guard hub.bindings[resolvedId] == connectionId else { return advanceApply(.hostRejected) }
        follow(path, slotId: resolvedId, connectionId: connectionId, boundHere: boundHere)
    }

    /// Honoured throughout an in-flight apply: stops watching, cancels any
    /// resend task, writes back what was there (or unbinds a newly created
    /// binding), and transitions to `.failed(.cancelled)`.
    func cancelApply() {
        guard applyCancellable(bindingFacts.progress), let replaced = bindingFacts.replaced else { return }
        stopApplyWatch()
        restoreBinding(replaced, cancelled: true)
        advanceApply(.cancelled)
    }

    func dismissApply() {
        advanceApply(.dismissed)
    }

    /// The page's Unbind: the pad lets go and the draft clears back to no destination.
    func unbindFromDraft() {
        guard let rawSlotId = bindingFacts.draft?.slotId else { return }
        unbind(slotId: rawSlotId)
    }

    /// Only the editor or completed setup for the released pad changes.
    /// A different pad's Apply and an unanswered setup keep their drafts.
    internal func clearUnboundDraft(slotId: String) {
        bindingFacts.rejected[slotId] = nil
        let applying = applyInFlight(bindingFacts.progress)
        if let replaced = bindingFacts.replaced, resolveCurrentSlotId(replaced.slotId) == slotId {
            stopApplyWatch()
            restoreType(replaced, slotId: slotId)
            bindingFacts.replaced = nil
            bindingFacts.progress = .idle
        }
        guard let draft = bindingFacts.draft, resolveCurrentSlotId(draft.slotId) == slotId, bindingFacts.replaced == nil else { return }
        if let setupFacts, !setupFacts.applied, !applying {
            return
        }
        bindingFacts.progress = .idle
        if setupFacts != nil {
            startSetup(seed: slotId)
        } else {
            resetBindingDraft(slotId: slotId, allowPreselect: false)
        }
    }

    private func stopApplyWatch() {
        bindingWatch.end()
        applyResendTask?.cancel()
        applyResendTask = nil
    }

    // MARK: - The draft's seed and candidate

    internal func currentChoice(_ slotId: String) -> BindingChoice {
        let resolvedId = resolveCurrentSlotId(slotId)
        let switches = slotPreferences.preferences(for: resolvedId)
        let standing = hub.rememberedBinding(for: resolvedId)
        let connectionId = hub.bindings[resolvedId] ?? standing?.connectionId
        let type = connectionId.flatMap { wifi.typeOverrides.typeFor(SlotKey(connectionId: $0, slotId: resolvedId)) }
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

    private func smartInitialChoice(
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
        if let refused = bindingFacts.rejected[slotId] {
            return refused.retryChoice(original)
        }
        guard original.connectionId == nil else { return original }
        let candidates = connections.filter { conn in
            (conn.live == .connected || conn.live == .ready) && destinationHasRoom(conn, for: slotId)
        }
        guard candidates.count == 1, let single = candidates.first else { return original }
        var preselected = original
        preselected.connectionId = single.id
        preselected.emulatedType = rememberedEmulateType(connectionId: single.id, slotId: slotId)
        return preselected
    }

    private func destinationHasRoom(_ conn: ConnectionSummary, for slotId: String) -> Bool {
        conn.kind == .moonlight || conn.boundSlotIds.contains(slotId) || conn.boundSlotIds.count < conn.maxControllers
    }

    private func rememberedEmulateType(connectionId: String, slotId: String) -> Int? {
        let key = SlotKey(connectionId: connectionId, slotId: slotId)
        return lastUsedEmulateTypes[key] ?? wifi.typeOverrides.typeFor(key)
    }

    internal func refreshCandidate(slots: [ControllerSlot]) {
        guard let draft = bindingFacts.draft else {
            bindingFacts.candidate = nil
            return
        }
        let resolved = resolveCurrentSlotId(draft.slotId)
        if let pad = input.slot(id: resolved) {
            bindingFacts.candidate = candidateSlot(pad, draft.current, slots: slots)
            return
        }
        if let offline = offlineSlots.first(where: { $0.id == resolved }) {
            bindingFacts.candidate = offlineCandidateSlot(offline, draft.current)
            return
        }
        bindingFacts.candidate = nil
    }

    /// The pad as the choice would bind it: the slot's own facts, the
    /// choice's switches, and the destination's catalog, probe and type.
    private func candidateSlot(_ pad: GameControllerInput.Slot, _ choice: BindingChoice, slots: [ControllerSlot]) -> ControllerSlot {
        let listed = slots.first { $0.id == pad.id }
        var slot = ControllerSlot(id: pad.id, name: pad.name, capabilities: listed?.capabilities ?? pad.capabilities, family: pad.family)
        slot.battery = listed?.battery
        slot.audioRoute = listed?.audioRoute
        let storedLightbar = listed?.preferences.lightbar ?? slotPreferences.preferences(for: pad.id).lightbar
        slot.preferences = SlotPreferences(choice, lightbar: storedLightbar)
        guard let connectionId = choice.connectionId else { return slot }
        slot.boundConnectionId = connectionId
        slot.boundStatus = hub.summary(connectionId)
        attachBindingFacts(to: &slot, gc: pad, connectionId: connectionId, facts: candidateFacts(choice, slotId: pad.id))
        return slot
    }

    private func offlineCandidateSlot(_ offline: ControllerSlot, _ choice: BindingChoice) -> ControllerSlot {
        var slot = offline
        slot.preferences = SlotPreferences(choice, lightbar: offline.preferences.lightbar)
        slot.boundConnectionId = choice.connectionId
        slot.boundStatus = choice.connectionId.flatMap { hub.summary($0) }
        if let connectionId = choice.connectionId {
            let synthetic = GameControllerInput.Slot(id: offline.id, name: offline.name)
            attachBindingFacts(to: &slot, gc: synthetic, connectionId: connectionId, facts: candidateFacts(choice, slotId: offline.id))
        }
        return slot
    }

    private func candidateFacts(_ choice: BindingChoice, slotId: String) -> SlotFactsSnapshot {
        var facts = SlotFactsSnapshot()
        facts.catalogs = wifi.catalogs
        facts.probes = wifi.capabilities
        facts.motion = wifi.motionStatus.state
        facts.moonlightHostTypes = Dictionary(uniqueKeysWithValues: moonlight.rememberedHosts.map { ($0.id, $0.emulatedType) })
        if let connectionId = choice.connectionId, let type = choice.emulatedType {
            facts.overrides[SlotKey(connectionId: connectionId, slotId: slotId)] = type
        }
        return facts
    }

    // MARK: - Writing a choice

    /// The switches first, then the type, then the binding, so the bind
    /// already carries the type the choice names.
    internal func write(_ choice: BindingChoice, slotId: String) {
        writeSwitches(choice, slotId: slotId)
        guard let connectionId = choice.connectionId else { return removeBinding(slotId: slotId) }
        let key = SlotKey(connectionId: connectionId, slotId: slotId)
        writeType(choice.emulatedType, key: key)
        if let type = choice.emulatedType {
            lastUsedEmulateTypes[key] = type
        }
        let boundHere = hub.bindings[slotId] == connectionId
        if boundHere {
            setEmulatedType(slotId: slotId, type: choice.emulatedType)
        } else {
            bind(slotId: slotId, connectionId: connectionId)
        }
    }

    internal func writeSwitches(_ choice: BindingChoice, slotId: String) {
        slotPreferences.setMotion(choice.motion, for: slotId)
        slotPreferences.setRumble(choice.rumble, for: slotId)
        slotPreferences.setTouchpadPick(choice.touchpad, for: slotId)
        slotPreferences.setMic(choice.mic, for: slotId)
        if choice.mic {
            audio.requestMicrophoneLeave()
        }
        slotPreferences.setSpeaker(choice.speaker, for: slotId)
    }

    internal func writeType(_ type: Int?, key: SlotKey) {
        guard let type else { return wifi.typeOverrides.clear(key) }
        wifi.typeOverrides.setType(type, for: key)
    }

    // MARK: - Following the host

    private func applyPath(_ connectionId: String) -> ApplyPath {
        guard !ConnectionHub.isMoonlight(connectionId) else { return .durable }
        let live = hub.summary(connectionId)?.live
        return sessionIsUp(live) ? .hostLive : .waitingForLink
    }

    private func follow(_ path: ApplyPath, slotId: String, connectionId: String, boundHere: Bool) {
        switch path {
        case .durable: return
        case .hostLive: resendWhereBound(slotId, on: connectionId, boundHere: boundHere)
        case .waitingForLink: reachForHost(connectionId)
        }
        bindingWatch.begin(sources: applySources(slotId: slotId, connectionId: connectionId), onEvent: advanceApply)
    }

    /// A pad already bound here may change nothing its descriptor carries,
    /// so the descriptor is sent again for the host to confirm; a new
    /// binding's attach sends it by itself.
    private func resendWhereBound(_ slotId: String, on connectionId: String, boundHere: Bool) {
        applyResendTask?.cancel()
        applyResendTask = nil
        guard boundHere, let conn = wifi.get(connectionId) else { return }
        applyResendTask = Task { @MainActor [weak self] in
            guard let self else { return }
            await wifi.resendSlot(slotId, on: conn)
            if !Task.isCancelled {
                applyResendTask = nil
            }
        }
    }

    private func reachForHost(_ connectionId: String) {
        guard hub.summary(connectionId)?.live != .connecting else { return }
        reconnect(connectionId)
    }

    private func applySources(slotId: String, connectionId: String) -> [AnyPublisher<ApplyEvent, Never>] {
        let rejected = wifi.slotRegistrationFailed
            .filter { $0 == slotId }
            .map { _ in ApplyEvent.hostRejected }
        let linkUp = hub.connectionsPublisher
            .compactMap { rows in rows.first { $0.id == connectionId }?.live }
            .filter(sessionIsUp)
            .map { _ in ApplyEvent.putSent }
        let padLeft = input.slotsPublisher
            .filter { [weak self] slots in
                let targetId = self?.resolveCurrentSlotId(slotId) ?? slotId
                return !slots.contains { $0.id == targetId }
            }
            .map { _ in ApplyEvent.padGone }
        let confirmed = confirmations(slotId, on: connectionId)
        return [confirmed, rejected.eraseToAnyPublisher(), linkUp.eraseToAnyPublisher(), padLeft.eraseToAnyPublisher()]
    }

    /// Every time the satellite confirms this pad from now on, on whichever
    /// connection object the pool holds for it; another pad's confirmation
    /// on the same satellite is not this one's.
    private func confirmations(_ slotId: String, on connectionId: String) -> AnyPublisher<ApplyEvent, Never> {
        wifi.connectionsPublisher
            .map { pool in pool[connectionId] }
            .removeDuplicates { $0 === $1 }
            .map { conn in confirmedSlot(slotId, on: conn) }
            .switchToLatest()
            .eraseToAnyPublisher()
    }

    private func advanceApply(_ event: ApplyEvent) {
        let before = bindingFacts.progress
        let next = reduceApply(before, event)
        if bindingFacts.progress != next {
            bindingFacts.progress = next
        }
        let ended = applyInFlight(before) && !applyInFlight(next)
        if ended {
            stopApplyWatch()
            if next == .failed(.rejected), let replaced = bindingFacts.replaced {
                restoreBinding(replaced, cancelled: false)
            }
        }
        let landed = next == .done && before != .done
        if landed, let replaced = bindingFacts.replaced,
           bindingFacts.draft?.slotId == resolveCurrentSlotId(replaced.slotId)
        {
            markDraftApplied()
            markSetupApplied()
        }
        if ended || landed {
            bindingFacts.replaced = nil
        }
    }

    private func markDraftApplied() {
        guard let draft = bindingFacts.draft else { return }
        bindingFacts.draft = reduce(draft, .applied)
    }

    /// A page that opens or leaves starts with no overlay, unless an apply still runs.
    private func settleEndedApply() {
        guard !applyInFlight(bindingFacts.progress) else { return }
        if bindingFacts.progress != .idle {
            bindingFacts.progress = .idle
        }
    }
}

@MainActor
private func confirmedSlot(_ slotId: String, on conn: WifiConnection?) -> AnyPublisher<ApplyEvent, Never> {
    guard let conn else { return Empty().eraseToAnyPublisher() }
    return conn.applyCountPublisher(of: slotId)
        .dropFirst()
        .map { _ in ApplyEvent.hostConfirmed }
        .eraseToAnyPublisher()
}

/// A session is up while it is live or faltering.
func sessionIsUp(_ live: LinkState?) -> Bool {
    switch live {
    case .connected, .unstable: true
    case .found, .stale, .saved, .ready, .connecting, nil: false
    }
}

extension SlotPreferences {
    init(_ choice: BindingChoice, lightbar: Bool = true) {
        self.init(
            motion: choice.motion,
            rumble: choice.rumble,
            touchpad: choice.touchpad,
            mic: choice.mic,
            speaker: choice.speaker,
            lightbar: lightbar
        )
    }
}
