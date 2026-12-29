// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import Foundation

/// Pad arrivals, detachments, carrier fallbacks, remaps, input events, and intents on `InputPaths`.
extension InputPaths {

    // MARK: - Direct lanes

    func hidPadArrived(_ arrival: HidPadArrival) {
        let candidate = arrival.candidate
        tracking.pads[arrival.slotId] = PathPad(arrival: arrival, name: candidate.name, gate: arrival.lane.gate)
        if candidate.vendorId == DirectVendor.nintendo {
            tracking.arbitrator.assignNintendoUnit(forPad: arrival.slotId, productId: candidate.productId, in: tracking.pads)
        }
        arrival.lane.useRemap(remapTable(for: candidate, in: remaps.state))
        scheduler.after(ms: Self.devcapsDelayMs) { [weak self] in self?.logDevcaps(arrival) }
        let fallen = tracking.arbitrator.fallenBackCarrierIds(for: candidate)
        for id in fallen {
            tracking.pads.removeValue(forKey: id)
        }
        if candidate.model?.rule == .byModel {
            reduce(arrival.slotId, .connected(pathFacts(candidate, support: .pending, fellBack: !fallen.isEmpty)))
        }
        settle(arrival, attempt: 1)
    }

    func pathFacts(_ candidate: HidPadCandidate, support: GameControllerSupport, fellBack: Bool = false) -> PadPathFacts {
        var facts = PadPathFacts(
            model: candidate.model,
            decodable: true,
            gameController: support,
            stored: choices.choice(vendorId: candidate.vendorId, productId: candidate.productId)
        )
        facts.fellBackToStandard = fellBack
        return facts
    }

    private func settle(_ arrival: HidPadArrival, attempt: Int) {
        guard tracking.pads[arrival.slotId]?.arrival?.lane === arrival.lane else { return }
        switch settledSupport(supported: arrival.probe.supports(), attempt: attempt) {
        case .pending: scheduler.after(ms: GameControllerSettle.intervalMs) { [weak self] in self?.settle(arrival, attempt: attempt + 1) }
        case .shows: supportSettled(arrival, shows: true)
        case .doesNotShow: supportSettled(arrival, shows: false)
        }
    }

    private func supportSettled(_ arrival: HidPadArrival, shows: Bool) {
        if arrival.candidate.model?.rule == .byModel {
            reduce(arrival.slotId, .gameControllerResolved(shows: shows))
        } else if shows {
            tracking.pads.removeValue(forKey: arrival.slotId)
            tracking.arbitrator.nintendoPadUnits.removeValue(forKey: arrival.slotId)
            reader.release(slotId: arrival.slotId)
            Self.log.info("DIRECT released id=\(arrival.slotId, privacy: .public): GameController reads it")
        } else {
            reduce(arrival.slotId, .connected(pathFacts(arrival.candidate, support: .doesNotShow)))
        }
    }

    private func logDevcaps(_ arrival: HidPadArrival) {
        guard tracking.pads[arrival.slotId]?.arrival?.lane === arrival.lane else { return }
        let candidate = arrival.candidate
        let tally = arrival.lane.tally.snapshot()
        let firstMs = tally.firstReportMs.map(String.init) ?? "none"
        let vidpid = usbPathKey(vendorId: candidate.vendorId, productId: candidate.productId)
        let line = """
        DEVCAPS DIRECT id=\(arrival.slotId) vidpid=\(vidpid) transport=\(transportWord(candidate.transport)) \
        kind=\(laneKindWord(candidate.decoder)) name=\(candidate.name) firstReportMs=\(firstMs) \
        reportsFirstSecond=\(tally.reportsFirstSecond)
        """
        Self.log.info("\(line, privacy: .public)")
    }

    func hidPadRemoved(slotId: String) {
        guard let name = tracking.pads[slotId]?.arrival?.candidate.name else { return }
        reduce(slotId, .disconnected)
        tracking.pads.removeValue(forKey: slotId)
        tracking.arbitrator.nintendoPadUnits.removeValue(forKey: slotId)
        tracking.rawRates.removeValue(forKey: slotId)
        tracking.rawHz.removeValue(forKey: slotId)
        tracking.lastWrites.removeValue(forKey: slotId)
        tracking.refusals.removeValue(forKey: slotId)
        host?.hideDirectSlot(slotId)
        buttonCheck.laneGone(slotId: slotId)
        recordDrop(slotId, name: name)
        refreshOutputs()
        publishFacts()
    }

    func directLinkChanged(_ slotId: String) {
        guard tracking.pads[slotId] != nil else { return }
        refreshOutputs()
        publishFacts()
    }

    func claimRefused(_ slotId: String, _ refusal: ClaimRefusal) {
        guard tracking.pads[slotId] != nil else { return }
        tracking.refusals[slotId] = refusal
        Self.log.info("CLAIM refused id=\(slotId, privacy: .public) refusal=\(String(describing: refusal), privacy: .public)")
        refreshOutputs()
        publishFacts()
    }

    func releaseClaimsNow() {
        for key in tracking.pads.keys.sorted()
            where readsOnClaim(key) || tracking.pads[key]?.arrival?.candidate.model?.drivesItsOwnRumble == true
        {
            tracking.pads[key]?.arrival?.lane.output?.releaseNow()
        }
    }

    // MARK: - GameController carriers

    func gameControllerAttached(id: String, name: String, category: String, hasRumble: Bool) -> PadGate {
        if let existing = tracking.pads[id]?.gate ?? tracking.arbitrator.carriers[id]?.gate {
            return existing
        }

        let gate = makeGate(key: id)
        if let model = directModel(gameControllerCategory: category) {
            tracking.arbitrator.carriers[id] = PathCarrier(productId: model.productId, name: name, gate: gate, hasRumble: hasRumble)
            tracking.arbitrator.assignNintendoUnit(forCarrier: id, productId: model.productId, in: tracking.pads)
            scheduler.after(ms: CarrierFallbackRule.settleMs) { [weak self] in self?.carrierWindowClosed(id, gate: gate) }
            refreshOutputs()
            if let owner = tracking.arbitrator.soleOwner(ofCarrier: id, in: tracking.pads),
               let machine = tracking.pads[owner]?.machine,
               wantsInputEvents(machine)
            {
                tracking.arbitrator.carriers[id]?.gate.requestEvents()
            }
            publishFacts()
            return gate
        }
        tracking.pads[id] = PathPad(arrival: nil, name: name, gate: gate)
        reduce(id, .connected(PadPathFacts(model: nil, decodable: false, gameController: .shows, stored: nil)))
        return gate
    }

    func carrierWindowClosed(_ id: String, gate: PadGate) {
        guard tracking.arbitrator.carriers[id]?.gate === gate else { return }
        standCarriers(only: id, windowClosed: true)
        refreshOutputs()
        publishFacts()
    }

    func gameControllerDetached(id: String, name: String) {
        if let carrier = tracking.arbitrator.carriers.removeValue(forKey: id) {
            tracking.arbitrator.nintendoCarrierUnits.removeValue(forKey: id)
            let visible = carrier.gate.routed == .standard
            carrier.gate.route(nil)
            if tracking.pads[id]?.arrival == nil, tracking.pads[id] != nil {
                reduce(id, .disconnected)
                tracking.pads.removeValue(forKey: id)
            }
            if visible {
                recordDrop(id, name: name)
            }
            refreshOutputs()
            publishFacts()
            return
        }
        guard tracking.pads[id] != nil else { return }
        reduce(id, .disconnected)
        tracking.pads.removeValue(forKey: id)
        recordDrop(id, name: name)
        publishFacts()
    }

    func showsInputSlot(_ gameControllerId: String) -> Bool {
        guard let carrier = tracking.arbitrator.carriers[gameControllerId] else { return true }
        return carrier.gate.routed == .standard
    }

    // MARK: - Events, Intents, Remap & Telemetry

    func inputChanged(gateKey: String, source: InputSource) {
        let nowMs = clockMs()
        let key = tracking.pads[gateKey] != nil ? gateKey : tracking.arbitrator.soleOwner(ofCarrier: gateKey, in: tracking.pads)
        guard let key else { return }
        switch source {
        case .standard: reduce(key, .standardInputChanged(nowMs: nowMs))
        case .direct: reduce(key, .directInputChanged(nowMs: nowMs))
        }
    }

    func machineKey(forSlot slotId: String) -> String? {
        if tracking.pads[slotId] != nil {
            return slotId
        }
        guard tracking.arbitrator.carriers[slotId] != nil else { return nil }
        return tracking.arbitrator.soleOwner(ofCarrier: slotId, in: tracking.pads)
            ?? tracking.arbitrator.firstOwner(ofCarrier: slotId, in: tracking.pads)
    }

    func startCheck(slotId: String) {
        guard let key = machineKey(forSlot: slotId) else { return }
        tracking.pads[key]?.outcome = nil
        reduce(key, .checkStarted(nowMs: clockMs()))
        if tracking.checkTimer == nil {
            tracking.checkTimer = scheduler.every(ms: Self.checkTickMs) { [weak self] in self?.tick() }
        }
    }

    func pick(slotId: String, _ source: InputSource) -> Bool {
        guard let key = machineKey(forSlot: slotId), let pad = tracking.pads[key], pad.machine.canPick(source) else { return false }
        for each in sameModelLanes(of: key) {
            reduce(each, .userPicked(source))
        }
        return true
    }

    func retryClaim(slotId: String) {
        guard let key = machineKey(forSlot: slotId), let pad = tracking.pads[key] else { return }
        if pad.machine.phase == .offered {
            _ = pick(slotId: slotId, .direct)
            return
        }
        guard pad.machine.phase == .forwarding(.direct) else { return }
        var retried = false
        for each in sameModelLanes(of: key) where readsOnClaim(each) && tracking.pads[each]?.machine.phase == .forwarding(.direct) {
            tracking.refusals.removeValue(forKey: each)
            reader.claim(slotId: each)
            retried = true
        }
        if retried {
            refreshOutputs()
            publishFacts()
        }
    }

    func recheckInputMonitoring() {
        let hasRefusal = tracking.refusals.contains { key, refusal in
            refusal == .inputMonitoring && tracking.pads[key]?.machine.phase == .forwarding(.direct)
        }
        guard hasRefusal else { return }
        let capturedRelay = relay
        reader.checkInputMonitoringAccess { access in
            guard access == .granted else { return }
            if Thread.isMainThread {
                MainActor.assumeIsolated { capturedRelay.paths?.retryInputMonitoringRefusedClaims() }
            } else {
                DispatchQueue.main.async { MainActor.assumeIsolated { capturedRelay.paths?.retryInputMonitoringRefusedClaims() } }
            }
        }
    }

    func retryInputMonitoringRefusedClaims() {
        let keys = tracking.refusals
            .filter { $0.value == .inputMonitoring && tracking.pads[$0.key]?.machine.phase == .forwarding(.direct) }
            .map(\.key)
            .sorted()
        guard !keys.isEmpty else { return }
        for key in keys where readsOnClaim(key) {
            tracking.refusals.removeValue(forKey: key)
            reader.claim(slotId: key)
        }
        refreshOutputs()
        publishFacts()
    }

    func tick() {
        let nowMs = clockMs()
        for key in tracking.pads.filter({ $0.value.machine.check != nil }).keys.sorted() {
            reduce(key, .tick(nowMs: nowMs))
        }
        guard !tracking.pads.values.contains(where: { $0.machine.check != nil }) else { return }
        tracking.checkTimer?.cancel()
        tracking.checkTimer = nil
    }

    func slotsChanged(_ ids: [String]) {
        let present = Set(ids)
        for gone in tracking.players.numbers.keys where !present.contains(gone) {
            _ = tracking.players.disconnect(gone)
        }
        for id in ids {
            _ = tracking.players.connect(id)
        }
        publishFacts()
    }

    func recordDrop(_ identity: String, name: String) {
        guard tracking.bursts.recordDrop(identity, nowMs: clockMs()) else { return }
        Self.log.info("DISCONNECTS id=\(identity, privacy: .public): three drops within a minute")
        records.send(InputPathRecord(subject: name, note: .keepsDisconnecting))
    }

    func facts(forSlot slotId: String) -> SlotInputPath? {
        state[slotId]
    }

    func sampleRawRatesNow() {
        sampleRawRates(nowUs: uptimeUs())
    }

    func sampleRawRates(nowUs: UInt64) {
        for (key, pad) in tracking.pads {
            guard let lane = pad.arrival?.lane else { continue }
            let count = lane.tally.snapshot().reports
            tracking.rawHz[key] = tracking.rawRates[key, default: InputRateTracker()].sample(count: count, nowUs: nowUs)
            if let write = lane.writes.take() {
                tracking.lastWrites[key] = write
            }
        }
        publishFacts()
    }

    func beginButtonCheck(slotId: String) {
        let present = tracking.pads[slotId] != nil || tracking.arbitrator.carriers[slotId] != nil
        let name = tracking.pads[slotId]?.name ?? tracking.arbitrator.carriers[slotId]?.name ?? ""
        buttonCheck.begin(slotId: slotId, name: name, lane: tracking.pads[slotId]?.arrival?.lane, present: present)
    }

    func remapsChanged(_ stored: [String: JoystickRemap]) {
        for pad in tracking.pads.values {
            guard let lane = pad.arrival?.lane else { continue }
            lane.useRemap(remapTable(for: lane.candidate, in: stored))
        }
    }

    private func sameModelLanes(of key: String) -> [String] {
        let model = tracking.pads[key]?.arrival.map(\.candidate.hardwareId)
        let sameModel = tracking.pads.filter { $0.value.arrival.map(\.candidate.hardwareId) == model && model != nil }.keys.sorted()
        return sameModel.isEmpty ? [key] : sameModel
    }
}
