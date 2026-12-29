// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import GameController

/// `InputPathHost` conformance, return-path forwarding, battery shims, and
/// static profile/feedback forwarders on `GameControllerInput`.
extension GameControllerInput: InputPathHost {

    // MARK: - InputPathHost & slot batching

    func admit(_ controller: GCController, id: String) -> PadGate {
        paths.gameControllerAttached(
            id: id,
            name: controller.vendorName ?? controller.productCategory,
            category: categoryOf(controller),
            hasRumble: controller.haptics != nil
        )
    }

    var isInSlotBatch: Bool {
        tracking.batchDepth > 0
    }

    var currentSlots: [Slot] {
        tracking.batchDepth > 0 ? tracking.stagedSlots : slots
    }

    func slot(id: String) -> Slot? {
        currentSlots.first { $0.id == id }
    }

    func mutateSlots(_ change: (inout [Slot]) -> Void) {
        if tracking.batchDepth > 0 {
            change(&tracking.stagedSlots)
        } else {
            change(&slots)
        }
    }

    func performSlotBatch(_ work: () -> Void) {
        if tracking.batchDepth == 0 {
            tracking.stagedSlots = slots
        }
        tracking.batchDepth += 1
        do {
            defer { tracking.batchDepth -= 1 }
            work()
        }
        if tracking.batchDepth == 0 {
            let committed = tracking.stagedSlots
            tracking.stagedSlots = []
            if committed != slots {
                slots = committed
            }
        }
    }

    func upsertSlot(_ slot: Slot) {
        mutateSlots { list in
            guard let index = list.firstIndex(where: { $0.id == slot.id }) else {
                list.append(slot)
                return
            }
            list[index].capabilities = slot.capabilities
            list[index].family = slot.family
        }
    }

    func showDirectSlot(_ slot: Slot, lane: HidPadLane) {
        let fresh = !currentSlots.contains { $0.id == slot.id }
        lane.use(feed: processor.feed(for: slot.id))
        upsertSlot(slot)
        let ownRumble = lane.candidate.model?.drivesItsOwnRumble == true
        padActuators.fileOutput(ownRumble ? lane.output : nil, for: slot.id)
        guard fresh else { return }
        batteryMonitor.startDirectBatteryHeartbeat(slot.id, lane: lane)
    }

    func hideDirectSlot(_ slotId: String) {
        guard currentSlots.contains(where: { $0.id == slotId }) else { return }
        mutateSlots { $0.removeAll { $0.id == slotId } }
        processor.remove(deviceId: slotId)
        padActuators.fileOutput(nil, for: slotId)
        batteryMonitor.cancelBatteryTimers(slotId)
    }

    func showCarrierSlot(_ gameControllerId: String, _ shown: Bool) {
        let showing = currentSlots.contains { $0.id == gameControllerId }
        guard shown != showing, let controller = tracking.controllersById[gameControllerId] else { return }
        if shown {
            attach(controller)
        } else {
            mutateSlots { $0.removeAll { $0.id == gameControllerId } }
            processor.remove(deviceId: gameControllerId)
            batteryMonitor.forgetStatus(gameControllerId)
        }
    }

    func carryOutput(directSlotId: String, via gameControllerId: String?) {
        let carrier = gameControllerId.flatMap { tracking.controllersById[$0] }
        guard tracking.controllersById[directSlotId] !== carrier else { return }
        fileController(carrier, for: directSlotId)
    }

    func directBatteryChanged(_ slotId: String, _ battery: PadBattery) {
        batteryMonitor.directBatteryChanged(slotId, battery)
    }

    // MARK: - Feedback & battery forwarders

    func fileController(_ controller: GCController?, for id: String) {
        tracking.controllersById[id] = controller
        padActuators.file(controller, for: id)
    }

    func applyLightbar(deviceId: String, r: UInt8, g: UInt8, b: UInt8) {
        feedback.pad(for: deviceId).post(lightbar: LightbarCommand(controllerIndex: 0, r: r, g: g, b: b))
    }

    func applyRumble(deviceId: String, strongMagnitude: UInt16, weakMagnitude: UInt16, durationMs: UInt16) {
        let command = RumbleCommand(
            controllerIndex: 0,
            strongMagnitude: strongMagnitude,
            weakMagnitude: weakMagnitude,
            durationMs: durationMs
        )
        feedback.pad(for: deviceId).post(rumble: command)
    }

    func applyTriggerEffects(deviceId: String, command: TriggerEffectsCommand) {
        feedback.pad(for: deviceId).post(triggerEffects: command)
    }

    func applyPlayerLeds(deviceId: String, player: Int) {
        feedback.pad(for: deviceId).post(player: player)
    }

    func setStreamingActive(_ active: Bool) {
        batteryMonitor.setStreamingActive(active, controllersById: tracking.controllersById)
    }

    func emitBattery(deviceId: String, controller: GCController, force: Bool) {
        batteryMonitor.emitBattery(deviceId: deviceId, controller: controller, force: force)
    }

    func beatDirectBattery(_ slotId: String, lane: HidPadLane?) {
        batteryMonitor.beatDirectBattery(slotId, lane: lane)
    }

    func showBattery(_ reading: BatteryReading, onSlot slotId: String) {
        mutateSlots { list in
            guard let index = list.firstIndex(where: { $0.id == slotId }), list[index].battery != reading else { return }
            list[index].battery = reading
        }
    }

    // MARK: - Static mapper forwarders

    static func isSystemRemote(_ controller: GCController) -> Bool {
        GameControllerProfileMapper.isSystemRemote(controller)
    }

    static func family(of controller: GCController) -> PadFamily {
        GameControllerProfileMapper.family(of: controller)
    }

    static func paddleInputs(_ pad: GCExtendedGamepad) -> PaddleInputs {
        GameControllerProfileMapper.paddleInputs(pad)
    }

    static func profileCapabilities(_ controller: GCController) -> ControllerCapabilities {
        GameControllerProfileMapper.profileCapabilities(controller)
    }

    static func elementAliases(_ profile: GCPhysicalInputProfile) -> [[String]] {
        GameControllerProfileMapper.elementAliases(profile)
    }

    static func profileCensus(_ profile: GCPhysicalInputProfile) -> String {
        GameControllerProfileMapper.profileCensus(profile)
    }

    static func profileInputs(_ resolved: ResolvedProfile, profile: GCPhysicalInputProfile) -> ProfileInputs {
        GameControllerProfileMapper.profileInputs(resolved, profile: profile)
    }

    nonisolated static func hasTriggerMotors(_ localities: Set<GCHapticsLocality>) -> Bool {
        GameControllerProfileMapper.hasTriggerMotors(localities)
    }

    nonisolated static func touchpadInputs(_ pad: GCExtendedGamepad) -> TouchpadInputs? {
        GameControllerProfileMapper.touchpadInputs(pad)
    }

    nonisolated static func padSample(_ pad: GCExtendedGamepad, paddles: PaddleInputs = []) -> PadSample {
        GameControllerProfileMapper.padSample(pad, paddles: paddles)
    }

    nonisolated static func heldButtons(_ pad: GCExtendedGamepad) -> WireButtonWord {
        GameControllerProfileMapper.heldButtons(pad)
    }

    nonisolated static func heldPaddles(_ paddles: PaddleInputs) -> UInt32 {
        GameControllerProfileMapper.heldPaddles(paddles)
    }

    nonisolated static func profileSample(_ inputs: ProfileInputs) -> ProfileSample {
        GameControllerProfileMapper.profileSample(inputs)
    }

    nonisolated static func play(_ effect: DualSenseTriggerEffect, on trigger: GCDualSenseAdaptiveTrigger) {
        GameControllerProfileMapper.play(effect, on: trigger)
    }

    nonisolated static func positionalStrengths(_ values: [Float]) -> GCDualSenseAdaptiveTrigger.PositionalResistiveStrengths {
        GameControllerProfileMapper.positionalStrengths(values)
    }

    nonisolated static func positionalAmplitudes(_ values: [Float]) -> GCDualSenseAdaptiveTrigger.PositionalAmplitudes {
        GameControllerProfileMapper.positionalAmplitudes(values)
    }

    nonisolated static func playerIndex(for player: Int) -> GCControllerPlayerIndex {
        GameControllerProfileMapper.playerIndex(for: player)
    }

    nonisolated static func player(for index: GCControllerPlayerIndex) -> Int {
        GameControllerProfileMapper.player(for: index)
    }

    nonisolated static func controllerBattery(level: Float, state: GCDeviceBattery.State) -> PadBattery? {
        GameControllerProfileMapper.controllerBattery(level: level, state: state)
    }

    nonisolated static func batteryStatus(_ state: GCDeviceBattery.State) -> BatteryStatus {
        GameControllerProfileMapper.batteryStatus(state)
    }
}

func batteryReading(_ battery: PadBattery) -> BatteryReading {
    let known = battery.level != ProtocolConstants.batteryLevelUnknown
    let level = known ? Int(battery.level) : nil
    return BatteryReading(level: level, state: batteryChargeState(battery.status))
}

func batteryChargeState(_ status: BatteryStatus) -> BatteryChargeState {
    switch status {
    case .discharging: .discharging
    case .charging: .charging
    case .full: .full
    case .wired, .unknown: .unknown
    }
}
