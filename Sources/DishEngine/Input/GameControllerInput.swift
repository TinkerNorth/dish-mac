// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Combine
import DishCore
import DishKernel
import Foundation
import GameController
import os

/// Consolidated mutable controller & slot tracking state owned by `GameControllerInput`.
struct GameControllerTrackingState {
    var batchDepth = 0
    var stagedSlots: [GameControllerInput.Slot] = []
    var handlerQueues: [String: DispatchQueue] = [:]
    var controllerIds: [ObjectIdentifier: String] = [:]
    var controllersById: [String: GCController] = [:]
}

/// Bridges GameController.framework into the input processor: one full
/// report per value change, plus the motion, touchpad and battery streams,
/// and the rumble and light-bar return paths.
@MainActor
final class GameControllerInput {

    static let log = Logger(subsystem: "com.tinkernorth.dish", category: "GC")
    nonisolated static let slotIdPrefix = "gc:"
    nonisolated static let unknownVendor = "unknown"

    typealias PaddleInputs = GameControllerProfileMapper.PaddleInputs
    typealias TouchpadInputs = GameControllerProfileMapper.TouchpadInputs
    typealias ProfileInputs = GameControllerProfileMapper.ProfileInputs

    /// One connected controller.
    struct Slot: Identifiable, Hashable {
        let id: String
        let name: String
        var capabilities: ControllerCapabilities = .none
        var battery: BatteryReading?
        var family: PadFamily = .other
        var trackpads: SteamTrackpads = .none
    }

    var slots: [Slot] = [] {
        didSet { slotsSubject.send(slots) }
    }

    private let slotsSubject = CurrentValueSubject<[Slot], Never>([])
    nonisolated let processor = GamepadInputProcessor()
    let paths: InputPaths
    let categoryOf: (GCController) -> String
    let padActuators: PadActuators
    let feedback: PadFeedback
    let batteryMonitor: ControllerBatteryMonitor
    private let news: NotificationCenter
    private nonisolated let observers = TrackedLock<[UncheckedTransfer<NSObjectProtocol>]>([], "gc.observers")
    var tracking = GameControllerTrackingState()

    var slotsPublisher: AnyPublisher<[Slot], Never> {
        slotsSubject.eraseToAnyPublisher()
    }

    var controllersById: [String: GCController] {
        tracking.controllersById
    }

    var batteryTimers: [String: any TickerHandle] {
        batteryMonitor.batteryTimers
    }

    var batteryStateTimers: [String: any TickerHandle] {
        batteryMonitor.batteryStateTimers
    }

    var batteryWorkQueue: DispatchQueue {
        batteryMonitor.batteryWorkQueue
    }

    nonisolated var monitorsBackgroundEvents: Bool {
        GCController.shouldMonitorBackgroundEvents
    }

    init(
        connected: [GCController],
        news: NotificationCenter,
        paths: InputPaths,
        categoryOf: @escaping (GCController) -> String = { $0.productCategory },
        hostBattery: @escaping @Sendable () -> PadBattery,
        ticker: any MainActorTicker
    ) {
        self.news = news
        self.paths = paths
        self.categoryOf = categoryOf
        let actuators = PadActuators(queue: ThreadRole.feedback.queue(label: "dish.feedback", qos: .userInteractive))
        padActuators = actuators
        feedback = PadFeedback(actuators: actuators.actuators, queue: actuators.queue)
        batteryMonitor = ControllerBatteryMonitor(processor: processor, hostBattery: hostBattery, ticker: ticker)
        batteryMonitor.isSlotPresent = { [weak self] id in self?.currentSlots.contains { $0.id == id } ?? false }
        batteryMonitor.onShowBattery = { [weak self] reading, id in self?.showBattery(reading, onSlot: id) }
        installNotifications()
        self.paths.host = self
        self.paths.start(processor: processor)
        for controller in connected {
            attach(controller)
        }
    }

    deinit {
        for observer in observers.withLock({ $0 }) {
            news.removeObserver(observer.value)
        }
    }

    /// Stops active rumble motors on every pad asynchronously (`X-21`).
    func stopAllRumble() {
        feedback.stopAllRumble()
        padActuators.stopAllRumble()
    }

    /// Stops and shuts down every active rumble motor before app quit (`X-21`).
    func stopAllRumbleBeforeQuit() {
        feedback.stopAllRumble()
        padActuators.stopAllRumbleBeforeQuit()
    }

    private func installNotifications() {
        let connectToken = news.addObserver(forName: .GCControllerDidConnect, object: nil, queue: .main) { [weak self] note in
            guard let controller = note.object as? GCController else { return }
            let transfer = UncheckedTransfer(value: controller)
            MainActor.assumeIsolated { self?.attach(transfer.value) }
        }

        let disconnectToken = news.addObserver(forName: .GCControllerDidDisconnect, object: nil, queue: .main) { [weak self] note in
            guard let controller = note.object as? GCController else { return }
            let transfer = UncheckedTransfer(value: controller)
            MainActor.assumeIsolated { self?.detach(transfer.value) }
        }
        observers.withLock {
            $0 = [UncheckedTransfer(value: connectToken), UncheckedTransfer(value: disconnectToken)]
        }
    }

    // MARK: - Attach / detach

    func attach(_ controller: GCController) {
        guard !Self.isSystemRemote(controller) else { return }
        GCController.shouldMonitorBackgroundEvents = true
        if let pad = controller.extendedGamepad {
            attachExtended(controller, pad: pad)
        } else {
            attachByProfile(controller)
        }
    }

    func attachExtended(_ controller: GCController, pad: GCExtendedGamepad) {
        let id = slotId(for: controller)
        let gate = admit(controller, id: id)
        let feed = processor.feed(for: id)
        let paddles = Self.paddleInputs(pad)
        let capabilities = GameControllerProfileMapper.detectCapabilities(controller, pad: pad, paddles: paddles)
        recordSlot(id: id, controller: controller, capabilities: capabilities, family: Self.family(of: controller))
        controller.handlerQueue = handlerQueue(for: id)
        installReportHandler(pad: pad, paddles: paddles, gate: gate, feed: feed)
        installMotionHandler(controller: controller, gate: gate, feed: feed)
        installTouchpadHandlers(pad: pad, gate: gate, feed: feed)
        batteryMonitor.startBatteryTimer(deviceId: id, controller: controller, showsSlot: paths.showsInputSlot(id))
    }

    func attachByProfile(_ controller: GCController) {
        let profile = controller.physicalInputProfile
        let elements = Self.elementAliases(profile)
        let choice = chooseProfileLayout(
            productCategory: controller.productCategory,
            vendorName: controller.vendorName,
            elementNames: elements.flatMap(\.self)
        )
        let resolved = resolveProfile(ProfileLayout.of(choice.kind), elements: elements)
        let name = controller.vendorName ?? controller.productCategory
        guard resolved.isAdoptable else {
            GameControllerProfileMapper.logProfile(subject: name, choice: choice, resolved: resolved, adopted: false, log: Self.log)
            return
        }

        let id = slotId(for: controller)
        let gate = admit(controller, id: id)
        let feed = processor.feed(for: id)
        let firstSight = !currentSlots.contains { $0.id == id }
        recordSlot(id: id, controller: controller, capabilities: Self.profileCapabilities(controller), family: Self.family(of: controller))
        if firstSight {
            GameControllerProfileMapper.logProfile(subject: id, choice: choice, resolved: resolved, adopted: true, log: Self.log)
        }
        controller.handlerQueue = handlerQueue(for: id)
        installProfileHandler(profile: profile, inputs: Self.profileInputs(resolved, profile: profile), gate: gate, feed: feed)
        installMotionHandler(controller: controller, gate: gate, feed: feed)
        batteryMonitor.startBatteryTimer(deviceId: id, controller: controller, showsSlot: paths.showsInputSlot(id))
    }

    func slotId(for controller: GCController) -> String {
        let id = tracking.controllerIds[ObjectIdentifier(controller)] ?? stableId(for: controller)
        tracking.controllerIds[ObjectIdentifier(controller)] = id
        fileController(controller, for: id)
        return id
    }

    func recordSlot(id: String, controller: GCController, capabilities: ControllerCapabilities, family: PadFamily) {
        let name = controller.vendorName ?? controller.productCategory
        if paths.showsInputSlot(id) {
            upsertSlot(Slot(id: id, name: name, capabilities: capabilities, family: family))
        }

        let extended = controller.extendedGamepad == nil ? "no" : "yes"
        let profile = Self.profileCensus(controller.physicalInputProfile)
        Self.log.info("""
        DEVCAPS id=\(id, privacy: .public) name=\(name, privacy: .public) \
        productCategory=\(controller.productCategory, privacy: .public) \
        vendorName=\(controller.vendorName ?? "none", privacy: .public) family=\(String(describing: family), privacy: .public) \
        extendedGamepad=\(extended, privacy: .public) motion=\(capabilities.hasMotion) touchpad=\(capabilities.hasTouchpad) \
        rumble=\(capabilities.hasRumble) lightbar=\(capabilities.hasLightbar) battery=\(capabilities.hasBattery) \
        triggerRumble=\(capabilities.hasTriggerRumble) triggerEffects=\(capabilities.hasTriggerEffects) \
        playerLeds=\(capabilities.hasPlayerLeds) \
        extendedButtons=\(capabilities.hasExtendedButtons) \(profile, privacy: .public)
        """)
    }

    func handlerQueue(for id: String) -> DispatchQueue {
        if let queue = tracking.handlerQueues[id] {
            return queue
        }

        let queue = ThreadRole.input.queue(label: "com.tinkernorth.dish.input.\(id)", qos: .userInteractive)
        tracking.handlerQueues[id] = queue
        return queue
    }

    private func detach(_ controller: GCController) {
        guard let id = tracking.controllerIds.removeValue(forKey: ObjectIdentifier(controller)) else { return }
        controller.extendedGamepad?.valueChangedHandler = nil
        controller.physicalInputProfile.valueDidChangeHandler = nil
        controller.motion?.valueChangedHandler = nil
        if let pad = controller.extendedGamepad, let touchpad = Self.touchpadInputs(pad) {
            touchpad.primary.valueChangedHandler = nil
            touchpad.secondary.valueChangedHandler = nil
            touchpad.button.valueChangedHandler = nil
        }
        mutateSlots { $0.removeAll { $0.id == id } }
        processor.remove(deviceId: id)
        paths.gameControllerDetached(id: id, name: controller.vendorName ?? controller.productCategory)
        fileController(nil, for: id)
        batteryMonitor.forgetStatus(id)
    }

    private func stableId(for controller: GCController) -> String {
        let vendor = controller.vendorName ?? Self.unknownVendor
        let base = "\(Self.slotIdPrefix)\(vendor):\(controller.productCategory)"
        return lowestFreeSlotId(base: base, taken: Set(tracking.controllerIds.values))
    }

    // MARK: - Non-isolated handler installation

    private nonisolated func installReportHandler(pad: GCExtendedGamepad, paddles: PaddleInputs, gate: PadGate, feed: PadFeed) {
        pad.valueChangedHandler = { pad, _ in
            GameControllerProfileMapper.pushReport(pad: pad, paddles: paddles, gate: gate, feed: feed)
        }
    }

    private nonisolated func installProfileHandler(profile: GCPhysicalInputProfile, inputs: ProfileInputs, gate: PadGate, feed: PadFeed) {
        profile.valueDidChangeHandler = { _, _ in
            GameControllerProfileMapper.pushProfileReport(inputs: inputs, gate: gate, feed: feed)
        }
    }

    private nonisolated func installMotionHandler(controller: GCController, gate: PadGate, feed: PadFeed) {
        guard let motion = controller.motion else { return }
        if motion.sensorsRequireManualActivation {
            motion.sensorsActive = true
        }
        motion.valueChangedHandler = { motion in
            GameControllerProfileMapper.pushMotion(motion: motion, gate: gate, feed: feed)
        }
    }

    private nonisolated func installTouchpadHandlers(pad: GCExtendedGamepad, gate: PadGate, feed: PadFeed) {
        guard let touchpad = GameControllerProfileMapper.touchpadInputs(pad) else { return }
        let rebuild: () -> Void = {
            GameControllerProfileMapper.pushTouchpad(touchpad: touchpad, gate: gate, feed: feed)
        }
        touchpad.primary.valueChangedHandler = { _, _, _ in rebuild() }
        touchpad.secondary.valueChangedHandler = { _, _, _ in rebuild() }
        touchpad.button.valueChangedHandler = { _, _, _ in rebuild() }
    }
}

package func padName(fromSlotId slotId: String) -> String {
    guard slotId.hasPrefix(GameControllerInput.slotIdPrefix), let split = slotId.lastIndex(of: ":") else { return slotId }
    let vendor = String(slotId[slotId.index(slotId.startIndex, offsetBy: GameControllerInput.slotIdPrefix.count) ..< split])
    let category = String(slotId[slotId.index(after: split)...].prefix { $0 != "#" })
    return vendor == GameControllerInput.unknownVendor ? category : vendor
}
