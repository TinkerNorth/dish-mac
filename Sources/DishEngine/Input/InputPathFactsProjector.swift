// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore

/// Pure projection helpers building `SlotInputPath` facts, `DirectOffer` cards,
/// and `GameControllerInput.Slot` entries from `InputPathTrackingState`.
enum InputPathFactsProjector {

    static func directSlot(
        _ id: String,
        _ candidate: HidPadCandidate,
        _ output: OutputCarriage
    ) -> GameControllerInput.Slot {
        let rumbles = output.rumble == .carried || output.rumble == .ownReport
        let trackpads = candidate.model?.trackpads ?? .none
        let capabilities = ControllerCapabilities(
            hasMotion: candidate.model?.hasMotion ?? false,
            hasTouchpad: trackpads != .none,
            hasRumble: rumbles,
            hasBattery: true,
            hasPlayerLeds: output.carrierId != nil,
            hasExtendedButtons: candidate.model?.hasExtendedButtons ?? false
        )
        var slot = GameControllerInput.Slot(id: id, name: candidate.name, capabilities: capabilities, family: candidate.family)
        slot.trackpads = trackpads
        return slot
    }

    static func projectFacts(
        tracking: InputPathTrackingState,
        controllerIndex: ControllerIndex,
        nowMs: Int64,
        showsDirectSlot: (String) -> Bool,
        showsInputSlot: (String) -> Bool,
        machineKey: (String) -> String?
    ) -> [String: SlotInputPath] {
        var facts: [String: SlotInputPath] = [:]
        for key in tracking.pads.keys {
            facts[key] = padFacts(
                key,
                tracking: tracking,
                controllerIndex: controllerIndex,
                nowMs: nowMs,
                showsDirectSlot: showsDirectSlot
            )
        }
        for id in tracking.arbitrator.carriers.keys where showsInputSlot(id) {
            facts[id] = carrierFacts(id, tracking: tracking, nowMs: nowMs, machineKey: machineKey)
        }
        return facts
    }

    static func directOffers(
        tracking: InputPathTrackingState,
        readsOnClaim: (String) -> Bool,
        showsDirectSlot: (String) -> Bool
    ) -> [DirectOffer] {
        let lanes = tracking.pads.keys.filter(readsOnClaim).sorted()
        let byModel = Dictionary(grouping: lanes) { tracking.pads[$0]?.arrival?.candidate.hardwareId }
        return byModel.values.compactMap { keys in
            let sorted = keys.sorted()
            guard let first = sorted.first,
                  let candidate = tracking.pads[first]?.arrival?.candidate else { return nil }
            var offer = OfferLanes()
            offer.shown = sorted.contains(where: showsDirectSlot)
            offer.refusal = sorted.lazy.compactMap { tracking.refusals[$0] }.first
            offer.offered = sorted.contains { tracking.pads[$0]?.machine.phase == .offered }
            offer.asksInputMonitoring = sorted.contains { tracking.pads[$0]?.arrival?.candidate.needsInputMonitoring == true }
            offer.reading = sorted.contains { tracking.pads[$0]?.machine.phase == .forwarding(.direct) }
            guard let standing = offerStanding(offer) else { return nil }
            return DirectOffer(id: first, name: candidate.name, standing: standing)
        }.sorted { $0.id < $1.id }
    }

    private static func padFacts(
        _ key: String,
        tracking: InputPathTrackingState,
        controllerIndex: ControllerIndex,
        nowMs: Int64,
        showsDirectSlot: (String) -> Bool
    ) -> SlotInputPath? {
        guard let pad = tracking.pads[key],
              var facts = basePathFacts(pad.machine, outcome: pad.outcome, nowMs: nowMs) else
        {
            return nil
        }
        facts.playerNumber = tracking.players.number(for: key)
        facts.keepsDisconnecting = tracking.bursts.noticed.contains(key)
        guard let candidate = pad.arrival?.candidate else { return facts }
        guard showsDirectSlot(key) else { return nil }
        facts.rawReportHz = tracking.rawHz[key] ?? 0
        facts.layoutGuessed = candidate.layoutGuessed
        facts.remappable = readsDeclaredLayout(candidate)
        facts.capturable = candidate.capturable
        facts.rumble = tracking.arbitrator.carriage(of: key, in: tracking.pads).rumble
        facts.transport = candidate.transport
        facts.hardwareId = candidate.hardwareId
        facts.hardware = candidate.detail
        facts.usbDeviceId = candidate.usbDeviceId
        facts.expectMismatches = attachMismatches(candidate, index: controllerIndex)
        facts.lastWrite = tracking.lastWrites[key]
        facts.logicalIdentity = tracking.arbitrator.padIdentity(forKey: key, in: tracking.pads)
        return facts
    }

    private static func carrierFacts(
        _ id: String,
        tracking: InputPathTrackingState,
        nowMs: Int64,
        machineKey: (String) -> String?
    ) -> SlotInputPath? {
        guard let owner = machineKey(id), let pad = tracking.pads[owner] else { return nil }
        var facts = basePathFacts(pad.machine, outcome: pad.outcome, nowMs: nowMs)
        facts?.playerNumber = tracking.players.number(for: id)
        facts?.keepsDisconnecting = tracking.bursts.noticed.contains(id)
        facts?.transport = pad.arrival?.candidate.transport
        facts?.hardwareId = pad.arrival?.candidate.hardwareId
        facts?.hardware = pad.arrival?.candidate.detail
        facts?.usbDeviceId = pad.arrival?.candidate.usbDeviceId
        if let carrier = tracking.arbitrator.carriers[id] {
            facts?.logicalIdentity = tracking.arbitrator.carrierIdentity(forId: id, carrier: carrier)
        } else {
            facts?.logicalIdentity = tracking.arbitrator.padIdentity(forKey: owner, in: tracking.pads)
        }
        return facts
    }
}
