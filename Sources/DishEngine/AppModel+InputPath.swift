// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Combine
import DishCore
import Foundation

/// The input paths as intents: the "Not responding?" check and the user's
/// pick between Standard and Direct.
package extension AppModel {

    /// The pad's name, once per burst of three drops within a minute, for
    /// the app to word as its "keeps disconnecting" toast.
    var padKeepsDisconnecting: AnyPublisher<String, Never> {
        input.paths.records
            .filter { $0.note == .keepsDisconnecting }
            .map(\.subject)
            .eraseToAnyPublisher()
    }

    /// Watches both paths for five seconds on the pad's machine; the
    /// verdict lands in the slot's path facts and the flight recorder.
    func startInputCheck(slotId: String) {
        input.paths.startCheck(slotId: resolveCurrentSlotId(slotId))
    }

    /// Honoured only where `pathAvailable` allows the path; the pick is the
    /// model's, stored under `usb_path_choices`. Whether it was honoured.
    @discardableResult
    func pickInputPath(slotId: String, _ source: InputSource) -> Bool {
        input.paths.pick(slotId: resolveCurrentSlotId(slotId), source)
    }

    /// Retries claiming Direct on an opt-in pad whose previous claim was refused.
    func retryDirectClaim(slotId: String) {
        input.paths.retryClaim(slotId: resolveCurrentSlotId(slotId))
    }
}

extension AppModel {

    /// Every Direct lane hears its slot's pick in force; a Steam
    /// Controller's router routes its trackpads by it.
    func pushTrackpadPicks(_ preferences: [String: SlotPreferences]) {
        for (slotId, preference) in preferences {
            input.paths.setTrackpadPick(preference.touchpad, slotId: slotId)
        }
    }

    /// The paths over the stores they keep, and the Direct reader and the
    /// support capture the app hands in (neither opens anything otherwise).
    static func inputPaths(
        _ prefs: AppPreferenceStores,
        reader: HidPadReading?,
        capture: HidReportCapturing?,
        index: ControllerIndex
    ) -> InputPaths {
        InputPaths(
            choices: prefs.usbPaths,
            remaps: prefs.remaps,
            reader: reader ?? InertHidPadReader(),
            capture: capture ?? InertHidReportCapture(),
            controllerIndex: index
        )
    }

    /// The paths' facts into the shell's, every decision into the flight
    /// recorder, the slot list into the player numbers, and the Direct pads'
    /// raw rates onto the ticks Diagnostics and the live rates already run.
    func observeInputPaths() {
        let paths = input.paths
        paths.onTwinSlotMigrated = { [weak self] oldSlotId, newSlotId, identity in
            self?.handleTwinSlotMigrated(from: oldSlotId, to: newSlotId, identity: identity)
        }
        paths.statePublisher
            .sink { [weak self] facts in self?.applyInputPathFacts(facts) }
            .store(in: &cancellables)
        paths.offers.statePublisher
            .sink { [weak self] offers in self?.directOfferFacts = offers }
            .store(in: &cancellables)
        paths.records
            .sink { [weak self] record in self?.recordInputPath(record) }
            .store(in: &cancellables)
        paths.buttonCheck.statePublisher
            .sink { [weak self] facts in self?.buttonCheckFacts = facts }
            .store(in: &cancellables)
        paths.support.statePublisher
            .sink { [weak self] facts in self?.supportCaptureFacts = facts }
            .store(in: &cancellables)
        input.slotsPublisher
            .sink { [weak paths] slots in paths?.slotsChanged(slots.map(\.id)) }
            .store(in: &cancellables)
        diagnostics.useInputPaths(paths.facts(forSlot:), tick: paths.sampleRawRatesNow)
        telemetry.useTick(paths.sampleRawRatesNow)
    }

    private func applyInputPathFacts(_ facts: [String: SlotInputPath]) {
        if inputPathFacts != facts {
            inputPathFacts = facts
        }
        let stripped = facts.mapValues { path -> SlotInputPath in
            var copy = path
            copy.rawReportHz = nil
            copy.lastWrite = nil
            return copy
        }
        if inputPathGridFacts != stripped {
            inputPathGridFacts = stripped
        }
        var updatedIdentities = slotIdentities
        for (slotId, path) in facts {
            if let identity = path.logicalIdentity {
                updatedIdentities[slotId] = identity
            }
        }
        if slotIdentities != updatedIdentities {
            slotIdentities = updatedIdentities
        }
    }

    func handleTwinSlotMigrated(from oldSlotId: String, to newSlotId: String, identity: LogicalPadIdentity) {
        guard oldSlotId != newSlotId else { return }
        recordTwinAlias(from: oldSlotId, to: newSlotId, identity: identity)
        let targetSlot = input.slot(id: newSlotId)
        let capabilities = (targetSlot?.capabilities ?? .none).withAudio(audio.routes.state[newSlotId]?.function)
        hub.migrateSlot(from: oldSlotId, to: newSlotId, capabilities: capabilities, family: targetSlot?.family ?? .other)
        slotPreferences.migrate(from: oldSlotId, to: newSlotId)
        deadzonePreferences.migrate(from: oldSlotId, to: newSlotId)
        audio.mutes.migrate(from: oldSlotId, to: newSlotId)
        migrateLastUsedEmulateTypes(from: oldSlotId, to: newSlotId)
        migrateOpenDrafts(from: oldSlotId, to: newSlotId)
    }

    private func recordTwinAlias(from oldSlotId: String, to newSlotId: String, identity: LogicalPadIdentity) {
        var nextAliases = slotAliases
        for (key, value) in nextAliases where value == oldSlotId {
            nextAliases[key] = newSlotId
        }
        nextAliases.removeValue(forKey: newSlotId)
        nextAliases[oldSlotId] = newSlotId
        slotAliases = nextAliases
        slotIdentities[newSlotId] = identity
    }

    private func migrateLastUsedEmulateTypes(from oldSlotId: String, to newSlotId: String) {
        let matching = lastUsedEmulateTypes.filter { $0.key.slotId == oldSlotId }
        guard !matching.isEmpty else { return }
        var next = lastUsedEmulateTypes
        for (key, type) in matching {
            next.removeValue(forKey: key)
            next[SlotKey(connectionId: key.connectionId, slotId: newSlotId)] = type
        }
        lastUsedEmulateTypes = next
    }

    private func migrateOpenDrafts(from oldSlotId: String, to newSlotId: String) {
        if let draft = bindingFacts.draft, draft.slotId == oldSlotId {
            bindingFacts.draft = draft.replacingSlotId(newSlotId)
            refreshCandidate(slots: slots)
        }
        if let setup = setupFacts, let setupDraft = setup.draft, setupDraft.slotId == oldSlotId {
            setupFacts = setup.replacingDraftSlotId(newSlotId)
        }
    }

    /// Wall-clock milliseconds, as every other line of the log.
    private func recordInputPath(_ record: InputPathRecord) {
        let atMs = Int64(Date().timeIntervalSince1970 * 1000)
        diagnosticsLog.record([pathEvent(record.subject, record.note, atMs: atMs)])
    }
}
