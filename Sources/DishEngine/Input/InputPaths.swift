// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.
//
// Each pad's input source, driven on the main actor: one input-source
// machine per pad (a Direct pad the HID reader opened, or a pad
// GameController reads), its effects run against the pad's hot-path gate,
// the slot list and the stored picks, and the facts the cards and
// Diagnostics read, keyed by the slot id the UI shows.

import Combine
import DishCore
import DishKernel
import Foundation
import os

// MARK: - What the UI reads

/// Where a pad's "Not responding?" check stands.
package enum InputCheckPhase: Equatable {
    case idle
    /// Whole seconds left in the window, counted down on the check's tick.
    case running(secondsLeft: Int)
    case concluded(CheckVerdict, offer: CheckOffer)
}

/// Why a pad's rumble works or does not.
package enum RumbleCarriage: Equatable {
    /// GameController reads the pad and drives its motors itself.
    case ownController
    /// GameController's controller for the pad carries Dish's rumble.
    case carried
    /// The one controller GameController shows for the pad has no motors.
    case carrierHasNoMotors
    /// GameController shows no controller of the pad's kind.
    case noCarrier
    /// More than one controller or more than one pad of the kind is
    /// connected, so which carries which is unknown.
    case ambiguous
    /// Dish sends nothing back to this model.
    case notCarried
    /// Dish sends the pad's own rumble report: the 2026 Steam Controller.
    case ownReport
}

/// One visible slot's input path.
package struct SlotInputPath: Equatable {
    package var source: InputSource
    package var reason: InputSourceReason
    /// A real input change has arrived on the forwarded source.
    package var proven = false
    package var check = InputCheckPhase.idle
    /// The paths the user may move the pad onto now.
    package var picks: [InputSource] = []
    /// Reports per second off the wire, for a Direct pad.
    package var rawReportHz: Int?
    package var layoutGuessed = false
    /// Dish reads it through its declared layout, so "Check the buttons" can remap it.
    package var remappable = false
    /// "Help support this controller" can capture it.
    package var capturable = true
    package var rumble = RumbleCarriage.ownController
    /// The pad dropped three times within a minute.
    package var keepsDisconnecting = false
    package var playerNumber: Int?
    package var transport: HidTransport?
    package var hardwareId: HidHardwareId?
    /// What the pad's hardware showed at attach against its record's
    /// `expect`, one line per expectation it broke.
    package var expectMismatches: [String] = []
    /// The last write Dish sent the pad itself, and IOKit's answer.
    package var lastWrite: DirectWriteVerdict?
    /// What IOKit said of the hardware of the interface Dish reads.
    package var hardware: HidHardwareDetail?
    /// The IORegistry entry of the USB device that interface belongs to.
    package var usbDeviceId: UInt64?
    /// Hardware-stable twin identity across Standard <-> Direct slot swaps.
    package var logicalIdentity: LogicalPadIdentity?

    package init(source: InputSource, reason: InputSourceReason) {
        self.source = source
        self.reason = reason
    }
}

/// One line for the flight recorder: the pad, and what was decided.
package struct InputPathRecord: Equatable {
    package let subject: String
    package let note: PadPathNote

    package init(subject: String, note: PadPathNote) {
        self.subject = subject
        self.note = note
    }
}

// MARK: - Seams

/// What the paths do to the slot list and the return paths.
@MainActor
protocol InputPathHost: AnyObject {
    /// A Direct pad's slot, shown or updated.
    func showDirectSlot(_ slot: GameControllerInput.Slot, lane: HidPadLane)
    func hideDirectSlot(_ slotId: String)
    /// A Nintendo-category controller's own input slot, shown only while
    /// its model is read through GameController.
    func showCarrierSlot(_ gameControllerId: String, _ shown: Bool)
    /// The controller a Direct pad's rumble and player lights ride, or none.
    func carryOutput(directSlotId: String, via gameControllerId: String?)
    func directBatteryChanged(_ slotId: String, _ battery: PadBattery)
    /// Batches slot-list mutations during an output refresh so twin swaps never emit an empty frame.
    func performSlotBatch(_ work: () -> Void)
}

extension InputPathHost {
    func performSlotBatch(_ work: () -> Void) {
        work()
    }
}

/// A repeating main-actor timer.
@MainActor
protocol InputPathTimer: AnyObject {
    func cancel()
}

/// The main actor's clocks, a seam so a test moves time by hand.
@MainActor
protocol InputPathScheduler: AnyObject {
    func after(ms: Int, _ work: @escaping @MainActor () -> Void)
    func every(ms: Int, _ work: @escaping @MainActor () -> Void) -> InputPathTimer
}

// MARK: - The pads

/// A pad with a machine: a Direct lane, or a controller GameController reads.
struct PathPad {
    /// The lane the reader opened; nil for a GameController pad.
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

/// A controller GameController shows for a Direct-by-model pad: no input
/// slot of its own unless its model is picked Standard or Dish's reader
/// never opened the pad (`CarrierStanding`), and the carrier of the pad's
/// rumble and lights when the pairing is unambiguous.
struct PathCarrier {
    let productId: UInt16
    let name: String
    let gate: PadGate
    let hasRumble: Bool
    var standing = CarrierStanding.waiting
}

@MainActor
final class InputPaths: StateSource<[String: SlotInputPath]> {
    static let log = Logger(subsystem: "com.tinkernorth.dish", category: "Direct")
    static let checkTickMs = 1000
    /// The DEVCAPS DIRECT line waits for the first second's count.
    static let devcapsDelayMs = 1050

    /// Every path decision, check verdict and disconnect burst.
    let records = PassthroughSubject<InputPathRecord, Never>()
    weak var host: InputPathHost?

    let choices: UsbPathChoiceStore
    /// Each generic model's remap; a change swaps the lanes' tables.
    let remaps: JoystickRemapStore
    let buttonCheck: ButtonCheck
    let support: SupportCaptureService
    let reader: HidPadReading
    let scheduler: InputPathScheduler
    let clockMs: () -> Int64
    var pads: [String: PathPad] = [:]
    var carriers: [String: PathCarrier] = [:]
    var players = PlayerNumbers()
    var bursts = DisconnectBursts()
    var rawRates: [String: InputRateTracker] = [:]
    var rawHz: [String: Int] = [:]
    /// The opt-in lanes macOS would not let Dish open, by slot id.
    var refusals: [String: ClaimRefusal] = [:]
    /// The opt-in models the Controllers page offers to read directly.
    let offers = StateSource<[DirectOffer]>(initial: [])
    /// The controller data in force: read as each pad attaches, and handed
    /// to the reader as the rows it adds to the table.
    private(set) var controllerIndex: ControllerIndex
    /// Each Direct lane's last write, taken from its mailbox on the ticks.
    var lastWrites: [String: DirectWriteVerdict] = [:]
    /// Invoked inside a slot batch whenever a twin swap moves a controller from one visible slot ID to another.
    var onTwinSlotMigrated: ((_ oldSlotId: String, _ newSlotId: String, _ identity: LogicalPadIdentity) -> Void)?
    var lastVisibleByIdentity: [LogicalPadIdentity: String] = [:]
    /// Monotonically assigned logical unit indices per Nintendo pad/carrier so unplugging Pad 0 never renumbers Pad 1.
    var nintendoPadUnits: [String: Int] = [:]
    var nintendoCarrierUnits: [String: Int] = [:]
    var nextNintendoUnit: [UInt16: Int] = [:]
    var checkTimer: InputPathTimer?
    /// What the other threads' posts reach the paths through.
    let relay = PathsRelay()
    private var remapWatch: AnyCancellable?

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

    /// The reader starts once the processor it publishes into exists.
    func start(processor: GamepadInputProcessor) {
        var wiring = HidPadWiring(processor: processor, notify: makeNotify(), battery: makeBatteryPost(), captured: makeCapturePost())
        wiring.linkChanged = makeLinkPost()
        wiring.served = ServedDirectModels(index: controllerIndex)
        let events = HidPadEvents(arrived: makeArrivalPost(), removed: makeRemovalPost(), refused: makeRefusalPost())
        reader.start(wiring: wiring, events: events)
    }

    /// New controller data: the reader classifies the next arrivals against
    /// it, and a pad already attached keeps its record until it attaches
    /// again (section 6.5).
    func useControllerIndex(_ index: ControllerIndex) {
        guard index != controllerIndex else { return }
        controllerIndex = index
        reader.useServedModels(ServedDirectModels(index: index))
    }

    /// A gate for a pad's hot path that posts its events here.
    func makeGate(key: String) -> PadGate {
        PadGate(key: key, notify: makeNotify())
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

    // MARK: - The machine

    /// One event through the pad's machine, its effects run, the hot path's
    /// bits brought in line and the facts republished.
    func reduce(_ key: String, _ event: InputSourceEvent) {
        guard var pad = pads[key] else { return }
        let before = pad.machine
        let reduction = reduceInputSource(before, event)
        pad.machine = reduction.next
        pads[key] = pad
        for effect in reduction.effects {
            run(effect, key: key)
        }
        syncAttention(key, before: before)
        publishFacts()
    }

    private func run(_ effect: InputSourceEffect, key: String) {
        switch effect {
        case let .forward(source): forwarded(key, source)
        case .stopForwarding: stopped(key)
        case let .remember(source): remember(key, source)
        case let .verdict(verdict, offer): concluded(key, CheckOutcome(verdict: verdict, offer: offer))
        }
    }

    private func forwarded(_ key: String, _ source: InputSource) {
        guard let pad = pads[key] else { return }
        let reason = pad.machine.reason ?? .macOSReads
        pad.gate.route(source)
        let line = "PATH id=\(key) source=\(source.rawValue) reason=\(reason)"
        Self.log.info("\(line, privacy: .public)")
        records.send(InputPathRecord(subject: pad.name, note: .chosen(source, reason)))
        guard pad.arrival != nil else { return }
        if source == .direct {
            claimIfOptIn(key)
        }
        refreshOutputs()
    }

    /// An opt-in pad is opened and configured only now, on the user's pick.
    private func claimIfOptIn(_ key: String) {
        guard readsOnClaim(key) else { return }
        refusals.removeValue(forKey: key)
        reader.claim(slotId: key)
    }

    /// An opt-in pad no longer forwarded is given back as it came, and its
    /// slot goes: no Standard path takes its place.
    private func stopped(_ key: String) {
        pads[key]?.gate.route(nil)
        guard readsOnClaim(key) else { return }
        refusals.removeValue(forKey: key)
        reader.unclaim(slotId: key)
        refreshOutputs()
    }

    /// The lane waits for a claim before Dish opens or writes to it.
    func readsOnClaim(_ key: String) -> Bool {
        pads[key]?.arrival?.candidate.model?.rule == .optIn
    }

    private func remember(_ key: String, _ source: InputSource) {
        guard let candidate = pads[key]?.arrival?.candidate else { return }
        choices.setChoice(source, vendorId: candidate.vendorId, productId: candidate.productId)
    }

    private func concluded(_ key: String, _ outcome: CheckOutcome) {
        guard let pad = pads[key] else { return }
        pads[key]?.outcome = outcome
        Self.log.info("CHECK id=\(key, privacy: .public) verdict=\(String(describing: outcome.verdict), privacy: .public)")
        records.send(InputPathRecord(subject: pad.name, note: .verdict(outcome.verdict)))
    }

    /// The bits go up when the pad starts forwarding, when a check starts or
    /// ends with the pad still unproven, and come down once the machine
    /// needs no event. An event alone never raises them again, so a check
    /// hears each source at most once.
    private func syncAttention(_ key: String, before: InputSourceState) {
        guard let after = pads[key]?.machine else { return }
        let gates = attentionGates(key)
        let wants = wantsInputEvents(after)
        guard wants else {
            gates.forEach { $0.cancelEvents() }
            return
        }
        let movedSource = before.phase != after.phase
        let checkBegan = before.check == nil && after.check != nil
        let checkEnded = before.check != nil && after.check == nil
        let raise = movedSource || checkBegan || checkEnded
        guard raise else { return }
        gates.forEach { $0.requestEvents() }
    }

    /// A Direct lane hears GameController's side through its carriers.
    func attentionGates(_ key: String) -> [PadGate] {
        guard let pad = pads[key] else { return [] }
        let carrier = soleCarrier(of: key)?.gate
        return [pad.gate] + [carrier].compactMap(\.self)
    }
}

/// The paths, weakly, for a closure another thread runs: the reference is
/// read only once the closure has hopped to the main actor.
final class PathsRelay: @unchecked Sendable {
    weak var paths: InputPaths?
}

/// A forwarding pad needs events until a real change proves it, and while a
/// check runs.
func wantsInputEvents(_ state: InputSourceState) -> Bool {
    guard case .forwarding = state.phase else { return false }
    return !state.proven || state.check != nil
}

// MARK: - The live clocks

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
