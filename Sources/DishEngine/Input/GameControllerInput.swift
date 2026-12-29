// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Combine
import CoreHaptics
import DishCore
import Foundation
import GameController
import Observation
import os

/// MSG_BATTERY is a fixed 30 s cadence; the first sample waits for the
/// controller-add to settle.
let kBatteryPollIntervalSec = 30
let kBatteryFirstReportDelaySec = 1
/// `GCDeviceBattery` has no change notification, so a charging transition
/// is caught by this faster read-only poll.
let kBatteryStateWatchIntervalSec = 3

/// Bridges GameController.framework into the input processor: one full
/// report per value change, plus the motion, touchpad and battery streams,
/// and the rumble and light-bar return paths.
@MainActor
@Observable
final class GameControllerInput {

    static let log = Logger(subsystem: "com.tinkernorth.dish", category: "GC")

    /// One connected controller.
    struct Slot: Identifiable, Hashable {
        let id: String
        let name: String
        var capabilities: ControllerCapabilities = .none
        var battery: BatteryReading?
        /// The pad's family, which picks the catalog type it is emulated as.
        var family: PadFamily = .other
        /// A Steam Controller's trackpads, which the touchpad pick routes.
        var trackpads: SteamTrackpads = .none
    }

    var slots: [Slot] = [] {
        didSet { slotsSubject.send(slots) }
    }

    @ObservationIgnored var batchDepth = 0
    @ObservationIgnored var stagedSlots: [Slot] = []

    @ObservationIgnored private let slotsSubject = CurrentValueSubject<[Slot], Never>([])

    var slotsPublisher: AnyPublisher<[Slot], Never> {
        slotsSubject.eraseToAnyPublisher()
    }

    nonisolated let processor = GamepadInputProcessor()
    /// Each pad's input source, and the Direct reader behind it.
    let paths: InputPaths
    /// The framework's category word for a controller; a seam, since every
    /// snapshot controller a test can build reads "MFi".
    let categoryOf: (GCController) -> String
    /// The Mac's own battery: a blocking IOKit read, run on `batteryWorkQueue`.
    let hostBattery: @Sendable () -> PadBattery
    /// Each controller's handlers run on a serial queue of its own, so the
    /// hot path never waits behind the main thread or another pad; one per
    /// slot id, kept across a re-attach, so a pad's feed has one thread.
    private var handlerQueues: [String: DispatchQueue] = [:]

    @ObservationIgnored private nonisolated let observers = LockedBox<[NSObjectProtocol]>([], name: "gc.observers")
    private var controllerIds: [ObjectIdentifier: String] = [:]
    var controllersById: [String: GCController] = [:]
    /// What the feedback queue drives; touched only on that queue.
    let padActuators: PadActuators
    /// The pads' feedback: posted from any thread, actuated on its own queue.
    let feedback: PadFeedback
    var batteryTimers: [String: DispatchSourceTimer] = [:]
    /// IOKit's battery snapshot is a blocking call, kept off the main thread.
    let batteryWorkQueue = DispatchQueue(label: "dish.battery.iokit", qos: .utility)
    var batteryStateTimers: [String: DispatchSourceTimer] = [:]
    /// True while at least one controller streams; gates the 3 s battery state watch.
    var streamingActive = false
    /// The status each GameController pad last sent, for the state watch.
    var lastBatteryStatusRaw: [String: UInt8] = [:]

    /// `connected` is the launch sweep, the framework's list unless a test
    /// hands in its own. The paths start reading HID once they can publish.
    init(
        connected: [GCController] = GCController.controllers(),
        paths: InputPaths? = nil,
        categoryOf: @escaping (GCController) -> String = { $0.productCategory },
        hostBattery: @escaping @Sendable () -> PadBattery = liveHostBattery
    ) {
        self.paths = paths ?? InputPaths(choices: UsbPathChoiceStore())
        self.categoryOf = categoryOf
        self.hostBattery = hostBattery
        let actuators = PadActuators(queue: ThreadRole.feedback.queue(label: "dish.feedback", qos: .userInteractive))
        padActuators = actuators
        feedback = PadFeedback(actuators: actuators.actuators, queue: actuators.queue)
        let center = NotificationCenter.default
        let connectToken = center.addObserver(forName: .GCControllerDidConnect, object: nil, queue: .main) { [weak self] note in
            guard let self, let controller = note.object as? GCController else { return }
            let box = LockedBox(controller, name: "gc.connect")
            Task { @MainActor in self.attach(box.get()) }
        }
        let disconnectToken = center.addObserver(forName: .GCControllerDidDisconnect, object: nil, queue: .main) { [weak self] note in
            guard let self, let controller = note.object as? GCController else { return }
            let box = LockedBox(controller, name: "gc.disconnect")
            Task { @MainActor in self.detach(box.get()) }
        }
        observers.set([connectToken, disconnectToken])
        self.paths.host = self
        self.paths.start(processor: processor)
        for controller in connected {
            attach(controller)
        }
    }

    deinit {
        for observer in observers.get() {
            NotificationCenter.default.removeObserver(observer)
        }
    }

    // MARK: - Attach / detach

    /// The queue is the controller's before any handler is, so no event
    /// lands on the main queue first. Recording the slot is what hands the
    /// pad its dead zones (`observeDeadzones`), before its first report. A
    /// controller of a Direct-by-model category attaches as a carrier: its
    /// gate publishes nothing and its slot stays hidden until its model is
    /// picked Standard, which attaches it again.
    func attach(_ controller: GCController) {
        guard !Self.isSystemRemote(controller) else { return }
        Self.monitorBackgroundEvents()
        if let pad = controller.extendedGamepad {
            attachExtended(controller, pad: pad)
        } else {
            attachByProfile(controller)
        }
    }

    /// Rejects real physical Siri Remote / Apple TV media remotes unconditionally (`APP-EDGE-01`),
    /// while allowing synthetic in-memory `GCController.withMicroGamepad()` snapshots
    /// (`controller.isSnapshot == true`) to exercise the physical-profile adoption pipeline.
    static func isSystemRemote(_ controller: GCController) -> Bool {
        guard !controller.isSnapshot else { return false }
        if controller.extendedGamepad == nil, controller.microGamepad != nil {
            return true
        }
        if isSystemRemoteProductCategory(controller.productCategory) {
            return true
        }
        if let vendor = controller.vendorName, isSystemRemoteProductCategory(vendor) {
            return true
        }
        return false
    }

    /// A pad with the extended profile is read through its named inputs.
    func attachExtended(_ controller: GCController, pad: GCExtendedGamepad) {
        let id = slotId(for: controller)
        let gate = admit(controller, id: id)
        let feed = processor.feed(for: id)
        let paddles = Self.paddleInputs(pad)
        let capabilities = Self.detectCapabilities(controller, pad: pad, paddles: paddles)
        recordSlot(id: id, controller: controller, capabilities: capabilities, family: Self.family(of: controller))
        controller.handlerQueue = handlerQueue(for: id)
        installReportHandler(pad: pad, paddles: paddles, gate: gate, feed: feed)
        installMotionHandler(controller: controller, gate: gate, feed: feed)
        installTouchpadHandlers(pad: pad, gate: gate, feed: feed)
        startBatteryTimer(deviceId: id, controller: controller)
    }

    /// Input keeps reaching Dish while another app is frontmost. Set at a
    /// connect, never before the first one: macOS 12.3.1 crashed when the
    /// flag was set ahead of it (SDL 09086ae).
    private static func monitorBackgroundEvents() {
        GCController.shouldMonitorBackgroundEvents = true
    }

    /// Whether the framework delivers input while Dish is in the background.
    nonisolated var monitorsBackgroundEvents: Bool {
        GCController.shouldMonitorBackgroundEvents
    }

    /// The launch sweep and the connect notification can both fire for one
    /// pad; the same object keeps its id so a re-attach never reads as a
    /// second identical pad.
    func slotId(for controller: GCController) -> String {
        let id = controllerIds[ObjectIdentifier(controller)] ?? stableId(for: controller)
        controllerIds[ObjectIdentifier(controller)] = id
        fileController(controller, for: id)
        return id
    }

    /// `hasBattery` is always true: a pad without its own battery still
    /// reports the host Mac's. Only the DualSense takes trigger effects and
    /// has player LEDs the framework drives by player index.
    private static func detectCapabilities(
        _ controller: GCController,
        pad: GCExtendedGamepad,
        paddles: PaddleInputs
    ) -> ControllerCapabilities {
        let dualSense = pad is GCDualSenseGamepad
        return ControllerCapabilities(
            hasMotion: controller.motion != nil,
            hasTouchpad: touchpadInputs(pad) != nil,
            hasRumble: controller.haptics != nil,
            hasTriggerRumble: hasTriggerMotors(controller.haptics?.supportedLocalities ?? []),
            hasLightbar: controller.light != nil,
            hasBattery: true,
            hasTriggerEffects: dualSense,
            hasPlayerLeds: dualSense,
            hasExtendedButtons: !paddles.isEmpty
        )
    }

    /// The framework names a motor in each trigger, as it does for an Xbox
    /// Wireless Controller's impulse triggers.
    nonisolated static func hasTriggerMotors(_ localities: Set<GCHapticsLocality>) -> Bool {
        let left = localities.contains(.leftTrigger)
        let right = localities.contains(.rightTrigger)
        return left && right
    }

    /// The pad's family from the framework's product category; a category
    /// the framework exports no constant for is read by its words.
    static func family(of controller: GCController) -> PadFamily {
        switch controller.productCategory {
        case GCProductCategoryDualSense: .dualSense
        case GCProductCategoryDualShock4: .dualShock4
        case GCProductCategoryXboxOne: .xbox
        default: namedPadFamily(productCategory: controller.productCategory, vendorName: controller.vendorName)
        }
    }

    /// The DEVCAPS line names everything the framework says of the pad, so
    /// a pad nobody here has held can be read from a log; a carrier's is
    /// logged with no slot recorded.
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

    /// GameController coalesces simultaneous changes into one call, and the
    /// handler rebuilds the whole report from the snapshot every time, the
    /// paddles found at attach included. Nonisolated, so the compiler refuses
    /// a handler that reaches for main-actor state: it runs on the input queue.
    private nonisolated func installReportHandler(pad: GCExtendedGamepad, paddles: PaddleInputs, gate: PadGate, feed: PadFeed) {
        pad.valueChangedHandler = { pad, _ in
            Self.pushReport(pad: pad, paddles: paddles, gate: gate, feed: feed)
        }
    }

    private func detach(_ controller: GCController) {
        guard let id = controllerIds.removeValue(forKey: ObjectIdentifier(controller)) else { return }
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
        batteryTimers.removeValue(forKey: id)?.cancel()
        batteryStateTimers.removeValue(forKey: id)?.cancel()
        lastBatteryStatusRaw.removeValue(forKey: id)
    }

    /// Only the DualSense and DualShock 4 profiles expose a touchpad.
    nonisolated static func touchpadInputs(_ pad: GCExtendedGamepad) -> TouchpadInputs? {
        if let dualSense = pad as? GCDualSenseGamepad {
            return TouchpadInputs(
                primary: dualSense.touchpadPrimary,
                secondary: dualSense.touchpadSecondary,
                button: dualSense.touchpadButton
            )
        }
        if let dualShock = pad as? GCDualShockGamepad {
            return TouchpadInputs(
                primary: dualShock.touchpadPrimary,
                secondary: dualShock.touchpadSecondary,
                button: dualShock.touchpadButton
            )
        }
        return nil
    }

    struct TouchpadInputs {
        let primary: GCControllerDirectionPad
        let secondary: GCControllerDirectionPad
        let button: GCControllerButtonInput
    }

    // MARK: - Hot path

    /// Every handler call is a change; the gate says whether it is published.
    private nonisolated static func pushReport(pad: GCExtendedGamepad, paddles: PaddleInputs, gate: PadGate, feed: PadFeed) {
        guard gate.pass(.standard, changed: true) else {
            feed.forgetLatch()
            return
        }
        feed.publishIfChanged(wireReport(padSample(pad, paddles: paddles)))
    }

    /// The slot's handler queue, made on its first attach.
    func handlerQueue(for id: String) -> DispatchQueue {
        if let queue = handlerQueues[id] {
            return queue
        }
        let queue = ThreadRole.input.queue(label: "com.tinkernorth.dish.input.\(id)", qos: .userInteractive)
        handlerQueues[id] = queue
        return queue
    }

    /// The pad as GameController reads it, which is already the wire's
    /// orientation: both report a stick pushed up as positive y.
    nonisolated static func padSample(_ pad: GCExtendedGamepad, paddles: PaddleInputs = []) -> PadSample {
        PadSample(
            leftX: pad.leftThumbstick.xAxis.value,
            leftY: pad.leftThumbstick.yAxis.value,
            rightX: pad.rightThumbstick.xAxis.value,
            rightY: pad.rightThumbstick.yAxis.value,
            leftTrigger: pad.leftTrigger.value,
            rightTrigger: pad.rightTrigger.value,
            pressed: heldButtons(pad),
            extButtons: heldPaddles(paddles)
        )
    }

    nonisolated static func heldButtons(_ pad: GCExtendedGamepad) -> WireButtonWord {
        var word = WireButtonWord()
        collectPrimaryButtons(pad, into: &word)
        collectDpadAndSystemButtons(pad, into: &word)
        return word
    }

    @inline(__always)
    private nonisolated static func collectPrimaryButtons(_ pad: GCExtendedGamepad, into word: inout WireButtonWord) {
        if pad.buttonA.isPressed {
            word.insert(.faceA)
        }
        if pad.buttonB.isPressed {
            word.insert(.faceB)
        }
        if pad.buttonX.isPressed {
            word.insert(.faceX)
        }
        if pad.buttonY.isPressed {
            word.insert(.faceY)
        }
        if pad.leftShoulder.isPressed {
            word.insert(.leftShoulder)
        }
        if pad.rightShoulder.isPressed {
            word.insert(.rightShoulder)
        }
        if pad.buttonMenu.isPressed {
            word.insert(.start)
        }
    }

    @inline(__always)
    private nonisolated static func collectDpadAndSystemButtons(_ pad: GCExtendedGamepad, into word: inout WireButtonWord) {
        if pad.dpad.up.isPressed {
            word.insert(.dpadUp)
        }
        if pad.dpad.down.isPressed {
            word.insert(.dpadDown)
        }
        if pad.dpad.left.isPressed {
            word.insert(.dpadLeft)
        }
        if pad.dpad.right.isPressed {
            word.insert(.dpadRight)
        }
        if pad.buttonOptions?.isPressed == true {
            word.insert(.back)
        }
        if pad.buttonHome?.isPressed == true {
            word.insert(.guide)
        }
        if pad.leftThumbstickButton?.isPressed == true {
            word.insert(.leftThumb)
        }
        if pad.rightThumbstickButton?.isPressed == true {
            word.insert(.rightThumb)
        }
    }

    // MARK: - Identity

    nonisolated static let slotIdPrefix = "gc:"
    nonisolated static let unknownVendor = "unknown"

    /// GameController vends a fresh object on every reconnect and exposes no
    /// per-unit identifier, so the id is the vendor name and product
    /// category, which survive a replug. Two identical pads get the lowest
    /// free ordinal.
    private func stableId(for controller: GCController) -> String {
        let vendor = controller.vendorName ?? Self.unknownVendor
        let base = "\(Self.slotIdPrefix)\(vendor):\(controller.productCategory)"
        return lowestFreeSlotId(base: base, taken: Set(controllerIds.values))
    }
}

/// The name a pad is listed under, read back from its slot id when the pad
/// is not attached: the vendor's name, or the product category for a pad
/// that names no vendor, as the slot list shows it.
package func padName(fromSlotId slotId: String) -> String {
    guard slotId.hasPrefix(GameControllerInput.slotIdPrefix), let split = slotId.lastIndex(of: ":") else { return slotId }
    let vendor = String(slotId[slotId.index(slotId.startIndex, offsetBy: GameControllerInput.slotIdPrefix.count) ..< split])
    let category = String(slotId[slotId.index(after: split)...].prefix { $0 != "#" })
    return vendor == GameControllerInput.unknownVendor ? category : vendor
}
