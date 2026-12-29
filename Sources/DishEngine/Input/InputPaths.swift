// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Combine
import DishCore
import DishKernel
import Foundation
import os

/// Consolidated mutable state owned by `InputPaths` so the state machine keeps
/// `<= 18` stored properties and `<= 4` cross-extension mutable vars.
struct InputPathTrackingState {
    var pads: [String: PathPad] = [:]
    var arbitrator = NintendoCarrierArbitrator()
    var players = PlayerNumbers()
    var bursts = DisconnectBursts()
    var rawRates: [String: InputRateTracker] = [:]
    var rawHz: [String: Int] = [:]
    var refusals: [String: ClaimRefusal] = [:]
    var lastWrites: [String: DirectWriteVerdict] = [:]
    var checkTimer: (any TickerHandle)?
}

@MainActor
final class InputPaths: StateSource<[String: SlotInputPath]> {
    static let log = Logger(subsystem: "com.tinkernorth.dish", category: "Direct")
    static let checkTickMs = 1000
    static let devcapsDelayMs = 1050

    let records = PassthroughSubject<InputPathRecord, Never>()
    weak var host: InputPathHost?
    let choices: UsbPathChoiceStore
    let remaps: JoystickRemapStore
    let buttonCheck: ButtonCheck
    let support: SupportCaptureService
    let reader: HidPadReading
    let scheduler: InputPathScheduler
    let clockMs: () -> Int64
    let offers = StateSource<[DirectOffer]>(initial: [])
    private(set) var controllerIndex: ControllerIndex
    var onTwinSlotMigrated: ((_ oldSlotId: String, _ newSlotId: String, _ identity: LogicalPadIdentity) -> Void)?
    var tracking = InputPathTrackingState()
    let relay = PathsRelay()
    private var remapWatch: AnyCancellable?

    var pads: [String: PathPad] {
        tracking.pads
    }

    var refusals: [String: ClaimRefusal] {
        tracking.refusals
    }

    var lastWrites: [String: DirectWriteVerdict] {
        tracking.lastWrites
    }

    var lastVisibleByIdentity: [LogicalPadIdentity: String] {
        tracking.arbitrator.lastVisibleByIdentity
    }

    init(
        choices: UsbPathChoiceStore,
        remaps: JoystickRemapStore? = nil,
        reader: HidPadReading = InertHidPadReader(),
        capture: HidReportCapturing = InertHidReportCapture(),
        scheduler: InputPathScheduler = LiveInputPathScheduler(),
        clockMs: @escaping () -> Int64 = uptimeMs,
        controllerIndex: ControllerIndex = ControllerIndex(BundledControllerDb.empty, source: .bundled)
    ) {
        self.choices = choices
        self.controllerIndex = controllerIndex
        let remaps = remaps ?? JoystickRemapStore()
        self.remaps = remaps
        buttonCheck = ButtonCheck(store: remaps)
        support = SupportCaptureService(capture: capture, scheduler: scheduler)
        self.reader = reader
        self.scheduler = scheduler
        self.clockMs = clockMs
        super.init(initial: [:])
        relay.paths = self
        remapWatch = remaps.statePublisher.dropFirst().sink { [weak self] stored in self?.remapsChanged(stored) }
    }

    func start(processor: GamepadInputProcessor) {
        var wiring = HidPadWiring(processor: processor, notify: makeNotify(), battery: makeBatteryPost(), captured: makeCapturePost())
        wiring.linkChanged = makeLinkPost()
        wiring.served = ServedDirectModels(index: controllerIndex)
        let events = HidPadEvents(arrived: makeArrivalPost(), removed: makeRemovalPost(), refused: makeRefusalPost())
        reader.start(wiring: wiring, events: events)
    }

    func useControllerIndex(_ index: ControllerIndex) {
        guard index != controllerIndex else { return }
        controllerIndex = index
        reader.useServedModels(ServedDirectModels(index: index))
    }

    func makeGate(key: String) -> PadGate {
        PadGate(key: key, notify: makeNotify())
    }

    func readsOnClaim(_ key: String) -> Bool {
        tracking.pads[key]?.arrival?.candidate.model?.rule == .optIn
    }

    func showsDirectSlot(_ key: String) -> Bool {
        guard let pad = tracking.pads[key], let lane = pad.arrival?.lane else { return false }
        return pad.machine.phase == .forwarding(.direct) && lane.linked && tracking.refusals[key] == nil
    }

    func setTrackpadPick(_ pick: TouchpadPick, slotId: String) {
        tracking.pads[slotId]?.arrival?.lane.useTrackpadPick(pick)
    }

    // MARK: - Hops to the main actor

    private func makeNotify() -> PadGate.Notify {
        { [relay] key, source in
            DispatchQueue.main.async { MainActor.assumeIsolated { relay.paths?.inputChanged(gateKey: key, source: source) } }
        }
    }

    private func makeBatteryPost() -> @Sendable (String, PadBattery) -> Void {
        { [relay] slotId, battery in
            DispatchQueue.main.async { MainActor.assumeIsolated { relay.paths?.host?.directBatteryChanged(slotId, battery) } }
        }
    }

    private func makeArrivalPost() -> @Sendable (HidPadArrival) -> Void {
        { [relay] arrival in
            DispatchQueue.main.async { MainActor.assumeIsolated { relay.paths?.hidPadArrived(arrival) } }
        }
    }

    private func makeRemovalPost() -> @Sendable (String) -> Void {
        { [relay] slotId in
            DispatchQueue.main.async { MainActor.assumeIsolated { relay.paths?.hidPadRemoved(slotId: slotId) } }
        }
    }

    private func makeLinkPost() -> @Sendable (String) -> Void {
        { [relay] slotId in
            DispatchQueue.main.async { MainActor.assumeIsolated { relay.paths?.directLinkChanged(slotId) } }
        }
    }

    private func makeRefusalPost() -> @Sendable (String, ClaimRefusal) -> Void {
        { [relay] slotId, refusal in
            DispatchQueue.main.async { MainActor.assumeIsolated { relay.paths?.claimRefused(slotId, refusal) } }
        }
    }

    private func makeCapturePost() -> @Sendable (String, RawCapture) -> Void {
        { [relay] slotId, capture in
            DispatchQueue.main.async { MainActor.assumeIsolated { relay.paths?.buttonCheck.captured(slotId: slotId, capture) } }
        }
    }

    // MARK: - Machine & Projection

    func reduce(_ key: String, _ event: InputSourceEvent) {
        guard var pad = tracking.pads[key] else { return }
        let before = pad.machine
        let reduction = reduceInputSource(before, event)
        pad.machine = reduction.next
        tracking.pads[key] = pad
        for effect in reduction.effects {
            run(effect, key: key)
        }
        syncAttention(key, before: before)
        publishFacts()
    }

    func refreshOutputs() {
        let before = tracking.arbitrator.lastVisibleByIdentity
        let work = {
            for key in self.tracking.pads.keys.sorted() {
                self.showOrHide(key)
            }
            self.standCarriers(windowClosed: false)
            for id in self.tracking.arbitrator.carriers.keys.sorted() {
                guard let carrier = self.tracking.arbitrator.carriers[id] else { continue }
                let forwards = self.tracking.arbitrator.carrierForwards(id, carrier, in: self.tracking.pads)
                carrier.gate.route(forwards ? .standard : nil)
                self.host?.showCarrierSlot(id, forwards)
            }

            let after = self.tracking.arbitrator.visibleSlotIdsByIdentity(
                pads: self.tracking.pads,
                showsDirectSlot: { self.showsDirectSlot($0) },
                showsInputSlot: { self.showsInputSlot($0) }
            )
            for (identity, newId) in after {
                guard let oldId = before[identity], oldId != newId else { continue }
                self.onTwinSlotMigrated?(oldId, newId, identity)
            }
            self.tracking.arbitrator.lastVisibleByIdentity = after
        }
        if let host {
            host.performSlotBatch(work)
        } else {
            work()
        }
    }

    func publishFacts() {
        let facts = InputPathFactsProjector.projectFacts(
            tracking: tracking,
            controllerIndex: controllerIndex,
            nowMs: clockMs(),
            showsDirectSlot: { self.showsDirectSlot($0) },
            showsInputSlot: { self.showsInputSlot($0) },
            machineKey: { self.machineKey(forSlot: $0) }
        )
        setState(facts)
        let projectedOffers = InputPathFactsProjector.directOffers(
            tracking: tracking,
            readsOnClaim: { self.readsOnClaim($0) },
            showsDirectSlot: { self.showsDirectSlot($0) }
        )
        offers.setState(projectedOffers)
    }

    func standCarriers(only: String? = nil, windowClosed: Bool) {
        let fallen = tracking.arbitrator.standCarriers(only: only, windowClosed: windowClosed, pads: tracking.pads)
        for (id, carrier) in fallen {
            let model = directModel(vendorId: DirectVendor.nintendo, productId: carrier.productId)
            let stored = choices.choice(vendorId: DirectVendor.nintendo, productId: carrier.productId)
            var facts = PadPathFacts(model: model, decodable: false, gameController: .shows, stored: stored)
            facts.fellBackToStandard = true
            tracking.pads[id] = PathPad(arrival: nil, name: carrier.name, gate: carrier.gate)
            Self.log.info("FALLBACK id=\(id, privacy: .public): no Direct lane of its model in time")
            reduce(id, .connected(facts))
        }
    }

    private func showOrHide(_ key: String) {
        guard let pad = tracking.pads[key], let lane = pad.arrival?.lane else { return }
        guard showsDirectSlot(key) else {
            host?.carryOutput(directSlotId: key, via: nil)
            host?.hideDirectSlot(key)
            return
        }

        let output = tracking.arbitrator.carriage(of: key, in: tracking.pads)
        host?.carryOutput(directSlotId: key, via: output.carrierId)
        host?.showDirectSlot(InputPathFactsProjector.directSlot(key, lane.candidate, output), lane: lane)
    }

    private func run(_ effect: InputSourceEffect, key: String) {
        switch effect {
        case let .forward(source): forwarded(key, source)
        case .stopForwarding: stopped(key)
        case let .remember(source):
            if let candidate = tracking.pads[key]?.arrival?.candidate {
                choices.setChoice(source, vendorId: candidate.vendorId, productId: candidate.productId)
            }
        case let .verdict(verdict, offer):
            if let pad = tracking.pads[key] {
                tracking.pads[key]?.outcome = CheckOutcome(verdict: verdict, offer: offer)
                Self.log.info("CHECK id=\(key, privacy: .public) verdict=\(String(describing: verdict), privacy: .public)")
                records.send(InputPathRecord(subject: pad.name, note: .verdict(verdict)))
            }
        }
    }

    private func forwarded(_ key: String, _ source: InputSource) {
        guard let pad = tracking.pads[key] else { return }
        let reason = pad.machine.reason ?? .macOSReads
        pad.gate.route(source)
        let line = "PATH id=\(key) source=\(source.rawValue) reason=\(reason)"
        Self.log.info("\(line, privacy: .public)")
        records.send(InputPathRecord(subject: pad.name, note: .chosen(source, reason)))
        guard pad.arrival != nil else { return }
        if source == .direct, readsOnClaim(key) {
            tracking.refusals.removeValue(forKey: key)
            reader.claim(slotId: key)
        }
        refreshOutputs()
    }

    private func stopped(_ key: String) {
        tracking.pads[key]?.gate.route(nil)
        guard readsOnClaim(key) else { return }
        tracking.refusals.removeValue(forKey: key)
        reader.unclaim(slotId: key)
        refreshOutputs()
    }

    private func syncAttention(_ key: String, before: InputSourceState) {
        guard let pad = tracking.pads[key] else { return }
        let carrier = tracking.arbitrator.soleCarrier(of: key, in: tracking.pads)?.gate
        let gates = [pad.gate] + [carrier].compactMap(\.self)
        guard wantsInputEvents(pad.machine) else {
            gates.forEach { $0.cancelEvents() }
            return
        }

        let raise = before.phase != pad.machine.phase
            || (before.check == nil && pad.machine.check != nil)
            || (before.check != nil && pad.machine.check == nil)
        if raise {
            gates.forEach { $0.requestEvents() }
        }
    }
}

/// Weak relay for off-main posts; read only after hopping onto `@MainActor`.
final class PathsRelay: @unchecked Sendable {
    weak var paths: InputPaths?
}
