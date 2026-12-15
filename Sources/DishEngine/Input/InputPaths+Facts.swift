// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import Foundation

/// One carrier as the carriage rule reads it.
struct CarrierSeat: Equatable {
    let id: String
    let hasRumble: Bool
}

/// Which controller carries a Direct pad's rumble and lights, and the word
/// for its rumble.
struct OutputCarriage: Equatable {
    let carrierId: String?
    let rumble: RumbleCarriage
}

/// GameController carries a Direct pad's output only when exactly one
/// controller of the pad's kind and exactly one pad of its model are
/// connected: anything else could drive the wrong pad's motors.
func outputCarriage(model: DirectModel?, carriers: [CarrierSeat], padsOfModel: Int) -> OutputCarriage {
    if model?.drivesItsOwnRumble == true {
        return OutputCarriage(carrierId: nil, rumble: .ownReport)
    }
    guard let model, model.gameControllerCarriesOutput else { return OutputCarriage(carrierId: nil, rumble: .notCarried) }
    guard let only = carriers.first else { return OutputCarriage(carrierId: nil, rumble: .noCarrier) }
    let unambiguous = carriers.count == 1 && padsOfModel == 1
    guard unambiguous else { return OutputCarriage(carrierId: nil, rumble: .ambiguous) }
    return OutputCarriage(carrierId: only.id, rumble: only.hasRumble ? .carried : .carrierHasNoMotors)
}

/// A running check with its whole seconds left, else the last one's
/// verdict, else nothing.
func checkPhase(_ check: PadCheck?, outcome: CheckOutcome?, nowMs: Int64) -> InputCheckPhase {
    if let check {
        return .running(secondsLeft: checkSecondsLeft(check, nowMs: nowMs))
    }
    guard let outcome else { return .idle }
    return .concluded(outcome.verdict, offer: outcome.offer)
}

/// Rounded up, so the countdown reads 5 at the start and 1 in its last second.
func checkSecondsLeft(_ check: PadCheck, nowMs: Int64) -> Int {
    let leftMs = max(InputCheckWindow.durationMs - (nowMs - check.startedAtMs), 0)
    return Int((leftMs + 999) / 1000)
}

/// The pad's transport in the controller data's words; nil when IOKit
/// names neither USB nor Bluetooth.
package func controllerTransport(_ transport: HidTransport?) -> ControllerTransport? {
    switch transport {
    case .usb: .usb
    case .bluetooth: .bluetooth
    case .other, .unknown, nil: nil
    }
}

/// The candidate's hardware against its record's `expect`, as it attached.
func attachMismatches(_ candidate: HidPadCandidate, index: ControllerIndex) -> [String] {
    let transport = controllerTransport(candidate.transport)
    guard let record = index.record(vendorId: candidate.vendorId, productId: candidate.productId, transport: transport) else { return [] }
    return expectMismatches(record.expect, observed: candidate.observedEndpoints)
}

/// The facts every forwarding pad has, whichever path it is on.
func basePathFacts(_ machine: InputSourceState, outcome: CheckOutcome?, nowMs: Int64) -> SlotInputPath? {
    guard case let .forwarding(source) = machine.phase else { return nil }
    var facts = SlotInputPath(source: source, reason: machine.reason ?? .macOSReads)
    facts.proven = machine.proven
    facts.check = checkPhase(machine.check, outcome: outcome, nowMs: nowMs)
    facts.picks = InputSource.allCases.filter(machine.canPick)
    return facts
}

/// The slot list and the return paths follow the machines, and the facts
/// follow both.
extension InputPaths {

    // MARK: - Pairing a carrier with its pad

    private func nintendoPads(productId: UInt16) -> [String] {
        pads.filter { _, pad in
            let candidate = pad.arrival?.candidate
            return candidate?.vendorId == DirectVendor.nintendo && candidate?.productId == productId
        }.keys.sorted()
    }

    private func carrierIds(productId: UInt16) -> [String] {
        carriers.filter { $0.value.productId == productId }.keys.sorted()
    }

    /// The one carrier of a Direct pad, when the pairing is sure.
    func soleCarrier(of key: String) -> PathCarrier? {
        guard let candidate = pads[key]?.arrival?.candidate, candidate.vendorId == DirectVendor.nintendo else { return nil }
        let ids = carrierIds(productId: candidate.productId)
        let sure = ids.count == 1 && nintendoPads(productId: candidate.productId).count == 1
        return sure ? ids.first.flatMap { carriers[$0] } : nil
    }

    /// The one pad a carrier belongs to, when the pairing is sure.
    func soleOwner(ofCarrier id: String) -> String? {
        guard let carrier = carriers[id] else { return nil }
        let owners = nintendoPads(productId: carrier.productId)
        let sure = owners.count == 1 && carrierIds(productId: carrier.productId).count == 1
        return sure ? owners.first : nil
    }

    func firstOwner(ofCarrier id: String) -> String? {
        carriers[id].flatMap { nintendoPads(productId: $0.productId).first }
    }

    private func carriage(of key: String) -> OutputCarriage {
        guard let candidate = pads[key]?.arrival?.candidate else { return OutputCarriage(carrierId: nil, rumble: .notCarried) }
        let seats = carrierIds(productId: candidate.productId).compactMap { id in
            carriers[id].map { CarrierSeat(id: id, hasRumble: $0.hasRumble) }
        }
        let sameModel = pads.values.filter { $0.arrival?.candidate.hardwareId == candidate.hardwareId }.count
        let nintendo = candidate.vendorId == DirectVendor.nintendo
        return outputCarriage(model: candidate.model, carriers: nintendo ? seats : [], padsOfModel: sameModel)
    }

    private func modelForwardsStandard(productId: UInt16) -> Bool {
        nintendoPads(productId: productId).contains { pads[$0]?.machine.phase == .forwarding(.standard) }
    }

    func lanesOfModel(_ productId: UInt16) -> Int {
        nintendoPads(productId: productId).count
    }

    /// A waiting carrier publishes nothing; one that fell back publishes
    /// through its stand-in machine, or, once a lane of its model joined,
    /// as the lanes' machines say, like any carrier.
    private func carrierForwards(_ id: String, _ carrier: PathCarrier) -> Bool {
        switch carrier.standing {
        case .waiting: false
        case .followsLanes: modelForwardsStandard(productId: carrier.productId)
        case .fellBack: pads[id] != nil || modelForwardsStandard(productId: carrier.productId)
        }
    }

    // MARK: - The slot list and the return paths

    /// Idempotent: every Direct lane's slot shown or hidden, every
    /// carrier's standing, input slot and gate set, every pad's output
    /// carrier named. Batched so Standard <-> Direct swaps emit once and
    /// preserve twin slot bindings before the slot list publishes.
    func refreshOutputs() {
        let before = lastVisibleByIdentity
        let work = {
            for key in self.pads.keys.sorted() {
                self.showOrHide(key)
            }
            self.standCarriers(windowClosed: false)
            for id in self.carriers.keys.sorted() {
                guard let carrier = self.carriers[id] else { continue }
                let forwards = self.carrierForwards(id, carrier)
                carrier.gate.route(forwards ? .standard : nil)
                self.host?.showCarrierSlot(id, forwards)
            }
            let after = self.visibleSlotIdsByIdentity()
            self.notifyTwinMigrations(before: before, after: after)
            self.lastVisibleByIdentity = after
        }
        if let host {
            host.performSlotBatch(work)
        } else {
            work()
        }
    }

    private func visibleSlotIdsByIdentity() -> [LogicalPadIdentity: String] {
        var visible: [LogicalPadIdentity: String] = [:]
        for key in pads.keys.sorted() where showsDirectSlot(key) {
            if let identity = padIdentity(forKey: key) {
                visible[identity] = key
            }
        }
        for id in carriers.keys.sorted() where showsInputSlot(id) {
            if let carrier = carriers[id], let identity = carrierIdentity(forId: id, carrier: carrier) {
                visible[identity] = id
            }
        }
        return visible
    }

    private func notifyTwinMigrations(
        before: [LogicalPadIdentity: String],
        after: [LogicalPadIdentity: String]
    ) {
        for (identity, newId) in after {
            guard let oldId = before[identity], oldId != newId else { continue }
            onTwinSlotMigrated?(oldId, newId, identity)
        }
    }

    func assignNintendoUnit(forPad key: String, productId: UInt16) {
        if nintendoPadUnits[key] != nil {
            return
        }
        let usedByPads = Set(
            pads.compactMap { padKey, pad -> Int? in
                guard padKey != key,
                      let candidate = pad.arrival?.candidate,
                      candidate.vendorId == DirectVendor.nintendo,
                      candidate.productId == productId else { return nil }
                return nintendoPadUnits[padKey]
            }
        )
        let unpairedCarrierUnit = carriers.keys
            .filter { carriers[$0]?.productId == productId }
            .compactMap { nintendoCarrierUnits[$0] }
            .filter { !usedByPads.contains($0) }
            .min()
        nintendoPadUnits[key] = unpairedCarrierUnit ?? allocateNintendoUnit(productId: productId)
    }

    func assignNintendoUnit(forCarrier id: String, productId: UInt16) {
        if nintendoCarrierUnits[id] != nil {
            return
        }
        let usedByCarriers = Set(
            carriers.compactMap { carrierId, carrier -> Int? in
                guard carrierId != id, carrier.productId == productId else { return nil }
                return nintendoCarrierUnits[carrierId]
            }
        )
        let unpairedPadUnit = pads.keys
            .filter { padKey in
                guard let candidate = pads[padKey]?.arrival?.candidate else { return false }
                return candidate.vendorId == DirectVendor.nintendo && candidate.productId == productId
            }
            .compactMap { nintendoPadUnits[$0] }
            .filter { !usedByCarriers.contains($0) }
            .min()
        nintendoCarrierUnits[id] = unpairedPadUnit ?? allocateNintendoUnit(productId: productId)
    }

    private func allocateNintendoUnit(productId: UInt16) -> Int {
        let unit = nextNintendoUnit[productId, default: 0]
        nextNintendoUnit[productId] = unit + 1
        return unit
    }

    private func padIdentity(forKey key: String) -> LogicalPadIdentity? {
        guard let candidate = pads[key]?.arrival?.candidate else { return nil }
        if candidate.vendorId == DirectVendor.nintendo {
            let unit = nintendoPadUnits[key] ?? 0
            return LogicalPadIdentity(vendorId: candidate.vendorId, productId: candidate.productId, unitKey: "unit:\(unit)")
        }
        let ordinal = slotIdOrdinal(key)
        let unitKey = candidate.usbDeviceId.map { "usb:\($0):slot:\(ordinal)" } ?? "slot:\(ordinal)"
        return LogicalPadIdentity(vendorId: candidate.vendorId, productId: candidate.productId, unitKey: unitKey)
    }

    private func carrierIdentity(forId id: String, carrier: PathCarrier) -> LogicalPadIdentity? {
        let unit = nintendoCarrierUnits[id] ?? 0
        return LogicalPadIdentity(vendorId: DirectVendor.nintendo, productId: carrier.productId, unitKey: "unit:\(unit)")
    }

    private func showOrHide(_ key: String) {
        guard let pad = pads[key], let lane = pad.arrival?.lane else { return }
        guard showsDirectSlot(key) else {
            host?.carryOutput(directSlotId: key, via: nil)
            host?.hideDirectSlot(key)
            return
        }
        let output = carriage(of: key)
        host?.carryOutput(directSlotId: key, via: output.carrierId)
        host?.showDirectSlot(directSlot(key, lane.candidate, output), lane: lane)
    }

    /// A Direct lane is a pad on the page while it forwards, its controller
    /// is there (a receiver's slot may hold none) and macOS let Dish open it.
    func showsDirectSlot(_ key: String) -> Bool {
        guard let pad = pads[key], let lane = pad.arrival?.lane else { return false }
        let forwarding = pad.machine.phase == .forwarding(.direct)
        return forwarding && lane.linked && refusals[key] == nil
    }

    /// Motion where the pad has an IMU, rumble through a sure carrier or the
    /// pad's own report, player lights only through a sure carrier, a
    /// battery on every pad (its own where its reports carry one, else the
    /// Mac's, as on the GameController path), the extended buttons where
    /// the model's decoder fills the word, and a touchpad where the model
    /// has trackpads for the pick to route.
    func directSlot(_ id: String, _ candidate: HidPadCandidate, _ output: OutputCarriage) -> GameControllerInput.Slot {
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

    /// The slot's trackpad pick in force, for its lane's router; a pad that
    /// is not a Direct lane has no router to tell.
    func setTrackpadPick(_ pick: TouchpadPick, slotId: String) {
        pads[slotId]?.arrival?.lane.useTrackpadPick(pick)
    }

    // MARK: - The facts

    func publishFacts() {
        let nowMs = clockMs()
        var facts: [String: SlotInputPath] = [:]
        for key in pads.keys {
            facts[key] = padFacts(key, nowMs: nowMs)
        }
        for id in carriers.keys where showsInputSlot(id) {
            facts[id] = carrierFacts(id, nowMs: nowMs)
        }
        setState(facts)
        offers.setState(directOffers())
    }

    /// A Direct lane has facts only while its own slot shows.
    private func padFacts(_ key: String, nowMs: Int64) -> SlotInputPath? {
        guard let pad = pads[key], var facts = basePathFacts(pad.machine, outcome: pad.outcome, nowMs: nowMs) else { return nil }
        facts.playerNumber = players.number(for: key)
        facts.keepsDisconnecting = bursts.noticed.contains(key)
        guard let candidate = pad.arrival?.candidate else { return facts }
        guard showsDirectSlot(key) else { return nil }
        facts.rawReportHz = rawHz[key] ?? 0
        facts.layoutGuessed = candidate.layoutGuessed
        facts.remappable = readsDeclaredLayout(candidate)
        facts.capturable = candidate.capturable
        facts.rumble = carriage(of: key).rumble
        facts.transport = candidate.transport
        facts.hardwareId = candidate.hardwareId
        facts.hardware = candidate.detail
        facts.usbDeviceId = candidate.usbDeviceId
        facts.expectMismatches = attachMismatches(candidate, index: controllerIndex)
        facts.lastWrite = lastWrites[key]
        facts.logicalIdentity = padIdentity(forKey: key)
        return facts
    }

    /// A carrier read through GameController shows its pad's machine.
    private func carrierFacts(_ id: String, nowMs: Int64) -> SlotInputPath? {
        guard let owner = machineKey(forSlot: id), let pad = pads[owner] else { return nil }
        var facts = basePathFacts(pad.machine, outcome: pad.outcome, nowMs: nowMs)
        facts?.playerNumber = players.number(for: id)
        facts?.keepsDisconnecting = bursts.noticed.contains(id)
        facts?.transport = pad.arrival?.candidate.transport
        facts?.hardwareId = pad.arrival?.candidate.hardwareId
        facts?.hardware = pad.arrival?.candidate.detail
        facts?.usbDeviceId = pad.arrival?.candidate.usbDeviceId
        if let carrier = carriers[id] {
            facts?.logicalIdentity = carrierIdentity(forId: id, carrier: carrier)
        } else {
            facts?.logicalIdentity = padIdentity(forKey: owner)
        }
        return facts
    }
}
