// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import Foundation

// MARK: - UI-facing InputPath Models

package enum InputCheckPhase: Equatable {
    case idle
    case running(secondsLeft: Int)
    case concluded(CheckVerdict, offer: CheckOffer)
}

package enum RumbleCarriage: Equatable {
    case ownController
    case carried
    case carrierHasNoMotors
    case noCarrier
    case ambiguous
    case notCarried
    case ownReport
}

package struct SlotInputPath: Equatable {
    package var source: InputSource
    package var reason: InputSourceReason
    package var proven = false
    package var check = InputCheckPhase.idle
    package var picks: [InputSource] = []
    package var rawReportHz: Int?
    package var layoutGuessed = false
    package var remappable = false
    package var capturable = true
    package var rumble = RumbleCarriage.ownController
    package var keepsDisconnecting = false
    package var playerNumber: Int?
    package var transport: HidTransport?
    package var hardwareId: HidHardwareId?
    package var expectMismatches: [String] = []
    package var lastWrite: DirectWriteVerdict?
    package var hardware: HidHardwareDetail?
    package var usbDeviceId: UInt64?
    package var logicalIdentity: LogicalPadIdentity?

    package init(source: InputSource, reason: InputSourceReason) {
        self.source = source
        self.reason = reason
    }
}

package struct InputPathRecord: Equatable {
    package let subject: String
    package let note: PadPathNote

    package init(subject: String, note: PadPathNote) {
        self.subject = subject
        self.note = note
    }
}

package struct DirectOffer: Equatable, Identifiable {
    package let id: String
    package let name: String
    package let standing: DirectOfferStanding

    package init(id: String, name: String, standing: DirectOfferStanding) {
        self.id = id
        self.name = name
        self.standing = standing
    }
}

package enum DirectOfferStanding: Equatable {
    case offered(asksInputMonitoring: Bool)
    case refused(ClaimRefusal)
    case waitingForController
}

// MARK: - Seams & Internal Records

@MainActor
protocol InputPathHost: AnyObject {
    func showDirectSlot(_ slot: GameControllerInput.Slot, lane: HidPadLane)
    func hideDirectSlot(_ slotId: String)
    func showCarrierSlot(_ gameControllerId: String, _ shown: Bool)
    func carryOutput(directSlotId: String, via gameControllerId: String?)
    func directBatteryChanged(_ slotId: String, _ battery: PadBattery)
    func performSlotBatch(_ work: () -> Void)
}

extension InputPathHost {
    func performSlotBatch(_ work: () -> Void) {
        work()
    }
}

@MainActor
protocol InputPathTimer: AnyObject {
    func cancel()
}

@MainActor
protocol InputPathScheduler: AnyObject {
    func after(ms: Int, _ work: @escaping @MainActor () -> Void)
    func every(ms: Int, _ work: @escaping @MainActor () -> Void) -> InputPathTimer
}

struct PathPad {
    let arrival: HidPadArrival?
    let name: String
    let gate: PadGate
    var machine = InputSourceState.initial
    var outcome: CheckOutcome?
}

struct CheckOutcome: Equatable {
    let verdict: CheckVerdict
    let offer: CheckOffer
}

struct PathCarrier {
    let productId: UInt16
    let name: String
    let gate: PadGate
    let hasRumble: Bool
    var standing = CarrierStanding.waiting
}

struct CarrierSeat: Equatable {
    let id: String
    let hasRumble: Bool
}

struct OutputCarriage: Equatable {
    let carrierId: String?
    let rumble: RumbleCarriage
}

struct OfferLanes: Equatable {
    var shown = false
    var refusal: ClaimRefusal?
    var offered = false
    var asksInputMonitoring = false
    var reading = false
}

// MARK: - Pure Rules & Helpers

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

func offerStanding(_ lanes: OfferLanes) -> DirectOfferStanding? {
    if lanes.shown {
        return nil
    }
    if let refusal = lanes.refusal {
        return .refused(refusal)
    }
    if lanes.offered {
        return .offered(asksInputMonitoring: lanes.asksInputMonitoring)
    }
    return lanes.reading ? .waitingForController : nil
}

func checkPhase(_ check: PadCheck?, outcome: CheckOutcome?, nowMs: Int64) -> InputCheckPhase {
    if let check {
        return .running(secondsLeft: checkSecondsLeft(check, nowMs: nowMs))
    }
    guard let outcome else { return .idle }
    return .concluded(outcome.verdict, offer: outcome.offer)
}

func checkSecondsLeft(_ check: PadCheck, nowMs: Int64) -> Int {
    let leftMs = max(InputCheckWindow.durationMs - (nowMs - check.startedAtMs), 0)
    return Int((leftMs + 999) / 1000)
}

package func controllerTransport(_ transport: HidTransport?) -> ControllerTransport? {
    switch transport {
    case .usb: .usb
    case .bluetooth: .bluetooth
    case .other, .unknown, nil: nil
    }
}

func attachMismatches(_ candidate: HidPadCandidate, index: ControllerIndex) -> [String] {
    let transport = controllerTransport(candidate.transport)
    guard let record = index.record(vendorId: candidate.vendorId, productId: candidate.productId, transport: transport) else { return [] }
    return expectMismatches(record.expect, observed: candidate.observedEndpoints)
}

func basePathFacts(_ machine: InputSourceState, outcome: CheckOutcome?, nowMs: Int64) -> SlotInputPath? {
    guard case let .forwarding(source) = machine.phase else { return nil }
    var facts = SlotInputPath(source: source, reason: machine.reason ?? .macOSReads)
    facts.proven = machine.proven
    facts.check = checkPhase(machine.check, outcome: outcome, nowMs: nowMs)
    facts.picks = InputSource.allCases.filter(machine.canPick)
    return facts
}

func wantsInputEvents(_ state: InputSourceState) -> Bool {
    guard case .forwarding = state.phase else { return false }
    return !state.proven || state.check != nil
}

func transportWord(_ transport: HidTransport) -> String {
    switch transport {
    case .usb: "usb"
    case .bluetooth: "bluetooth"
    case let .other(word): word
    case .unknown: "unknown"
    }
}

func readsDeclaredLayout(_ candidate: HidPadCandidate) -> Bool {
    if case .hidGamepad = candidate.decoder {
        return true
    }
    return false
}

// MARK: - Live Clocks

@MainActor
final class LiveInputPathScheduler: InputPathScheduler {
    nonisolated init() {}

    func after(ms: Int, _ work: @escaping @MainActor () -> Void) {
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(ms)) { MainActor.assumeIsolated(work) }
    }

    func every(ms: Int, _ work: @escaping @MainActor () -> Void) -> InputPathTimer {
        LiveInputPathTimer(ms: ms, work: work)
    }
}

@MainActor
final class LiveInputPathTimer: InputPathTimer {
    private let source: DispatchSourceTimer

    init(ms: Int, work: @escaping @MainActor () -> Void) {
        source = DispatchSource.makeTimerSource(queue: .main)
        source.schedule(
            deadline: .now() + .milliseconds(ms),
            repeating: .milliseconds(ms),
            leeway: .milliseconds(max(5, ms / 10))
        )
        source.setEventHandler { MainActor.assumeIsolated(work) }
        source.resume()
    }

    func cancel() {
        source.cancel()
    }
}
