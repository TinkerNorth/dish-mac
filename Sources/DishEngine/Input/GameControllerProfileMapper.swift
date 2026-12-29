// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import GameController
import os

/// Stateless GameController profile, paddle, sensor, capability, battery, and
/// DualSense adaptive-trigger mapping helpers extracted from `GameControllerInput`.
enum GameControllerProfileMapper {

    typealias PaddleInputs = [(input: GCControllerButtonInput, bit: UInt32)]

    struct TouchpadInputs {
        let primary: GCControllerDirectionPad
        let secondary: GCControllerDirectionPad
        let button: GCControllerButtonInput
    }

    struct ProfileInputs {
        let pressed: [(input: GCControllerButtonInput, role: ProfileButtonRole)]
        let triggers: [(input: GCControllerButtonInput, side: PadSide)]
        let dpads: [GCControllerDirectionPad]
        let sticks: [(input: GCControllerDirectionPad, side: PadSide)]
    }

    // MARK: - Remote filtering, capabilities & family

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

    static func detectCapabilities(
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

    static func profileCapabilities(_ controller: GCController) -> ControllerCapabilities {
        ControllerCapabilities(
            hasMotion: controller.motion != nil,
            hasTouchpad: false,
            hasRumble: controller.haptics != nil,
            hasTriggerRumble: hasTriggerMotors(controller.haptics?.supportedLocalities ?? []),
            hasLightbar: controller.light != nil,
            hasBattery: true,
            hasTriggerEffects: false,
            hasPlayerLeds: false
        )
    }

    static func hasTriggerMotors(_ localities: Set<GCHapticsLocality>) -> Bool {
        localities.contains(.leftTrigger) && localities.contains(.rightTrigger)
    }

    static func family(of controller: GCController) -> PadFamily {
        switch controller.productCategory {
        case GCProductCategoryDualSense: .dualSense
        case GCProductCategoryDualShock4: .dualShock4
        case GCProductCategoryXboxOne: .xbox
        default: namedPadFamily(productCategory: controller.productCategory, vendorName: controller.vendorName)
        }
    }

    // MARK: - Extended gamepad, paddles & touchpad sampling

    static func paddleInputs(_ pad: GCExtendedGamepad) -> PaddleInputs {
        guard let xbox = pad as? GCXboxGamepad else { return [] }
        let pairs: [(GCControllerButtonInput?, UInt32)] = [
            (xbox.paddleButton1, ProtocolConstants.extButtonRightPaddle1),
            (xbox.paddleButton2, ProtocolConstants.extButtonRightPaddle2),
            (xbox.paddleButton3, ProtocolConstants.extButtonLeftPaddle1),
            (xbox.paddleButton4, ProtocolConstants.extButtonLeftPaddle2)
        ]
        let named = pairs.compactMap { paddle, bit in paddle.map { (input: $0, bit: bit) } }
        return named.count == pairs.count ? named : []
    }

    static func heldPaddles(_ paddles: PaddleInputs) -> UInt32 {
        paddles.reduce(0) { word, paddle in paddle.input.isPressed ? word | paddle.bit : word }
    }

    static func touchpadInputs(_ pad: GCExtendedGamepad) -> TouchpadInputs? {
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

    static func pushReport(pad: GCExtendedGamepad, paddles: PaddleInputs, gate: PadGate, feed: PadFeed) {
        guard gate.pass(.standard, changed: true) else {
            feed.forgetLatch()
            return
        }
        feed.publishIfChanged(wireReport(padSample(pad, paddles: paddles)))
    }

    static func padSample(_ pad: GCExtendedGamepad, paddles: PaddleInputs = []) -> PadSample {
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

    static func heldButtons(_ pad: GCExtendedGamepad) -> WireButtonWord {
        var word = WireButtonWord()
        collectPrimaryButtons(pad, into: &word)
        collectDpadAndSystemButtons(pad, into: &word)
        return word
    }

    @inline(__always)
    private static func collectPrimaryButtons(_ pad: GCExtendedGamepad, into word: inout WireButtonWord) {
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
    private static func collectDpadAndSystemButtons(_ pad: GCExtendedGamepad, into word: inout WireButtonWord) {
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

    // MARK: - Physical input profile adoption & sampling

    static func elementAliases(_ profile: GCPhysicalInputProfile) -> [[String]] {
        let byElement = Dictionary(grouping: profile.elements, by: { ObjectIdentifier($0.value) })
        return byElement.values.map { $0.map(\.key).sorted() }.sorted { $0.joined() < $1.joined() }
    }

    static func profileCensus(_ profile: GCPhysicalInputProfile) -> String {
        let names = profile.elements.keys.sorted().joined(separator: ", ")
        let counts = "allButtons=\(profile.allButtons.count) allAxes=\(profile.allAxes.count) allDpads=\(profile.allDpads.count)"
        return "elements=[\(names)] \(counts)"
    }

    static func logProfile(
        subject: String,
        choice: ProfileLayoutChoice,
        resolved: ResolvedProfile,
        adopted: Bool,
        log: Logger
    ) {
        let bound = (resolved.buttons.map(\.name) + resolved.directions.map(\.name)).joined(separator: ", ")
        let line = """
        DEVCAPS PROFILE subject=\(subject) adopted=\(adopted ? "yes" : "no") layout=\(choice.kind) \
        matchedOn=\(choice.evidence.rawValue) bound=[\(bound)] missing=[\(resolved.missing.joined(separator: ", "))] \
        unclaimed=[\(resolved.unclaimed.joined(separator: ", "))]
        """
        log.info("\(line, privacy: .public)")
    }

    static func profileInputs(_ resolved: ResolvedProfile, profile: GCPhysicalInputProfile) -> ProfileInputs {
        let buttons = resolved.buttons.compactMap { binding in profile.buttons[binding.name].map { (input: $0, role: binding.role) } }
        let directions = resolved.directions.compactMap { binding in profile.dpads[binding.name].map { (input: $0, role: binding.role) } }
        return ProfileInputs(
            pressed: buttons.filter { $0.role.analogSide == nil },
            triggers: buttons.compactMap { button in button.role.analogSide.map { (input: button.input, side: $0) } },
            dpads: directions.filter { $0.role.stickSide == nil }.map(\.input),
            sticks: directions.compactMap { direction in direction.role.stickSide.map { (input: direction.input, side: $0) } }
        )
    }

    static func pushProfileReport(inputs: ProfileInputs, gate: PadGate, feed: PadFeed) {
        guard gate.pass(.standard, changed: true) else {
            feed.forgetLatch()
            return
        }
        feed.publishIfChanged(wireReport(from: profileSample(inputs)))
    }

    static func profileSample(_ inputs: ProfileInputs) -> ProfileSample {
        var sample = ProfileSample()
        for (input, role) in inputs.pressed where input.isPressed {
            sample.press(role)
        }
        for (input, side) in inputs.triggers {
            sample.pull(side, input.value)
        }
        for dpad in inputs.dpads {
            pressDirectionPad(dpad, into: &sample)
        }
        for (input, side) in inputs.sticks {
            sample.steer(side, x: input.xAxis.value, y: input.yAxis.value)
        }
        return sample
    }

    private static func pressDirectionPad(_ dpad: GCControllerDirectionPad, into sample: inout ProfileSample) {
        if dpad.up.isPressed {
            sample.press(.button(.dpadUp))
        }
        if dpad.down.isPressed {
            sample.press(.button(.dpadDown))
        }
        if dpad.left.isPressed {
            sample.press(.button(.dpadLeft))
        }
        if dpad.right.isPressed {
            sample.press(.button(.dpadRight))
        }
    }
}

extension GameControllerProfileMapper {

    // MARK: - Sensors, triggers, player LEDs & battery conversion

    static func pushMotion(motion: GCMotion, gate: PadGate, feed: PadFeed) {
        guard gate.forwards(.standard) else { return }
        let haveGyro = motion.hasRotationRate
        let haveAccel = motion.hasGravityAndUserAcceleration
        guard haveGyro || haveAccel else { return }
        let rate = motion.rotationRate
        let gravity = motion.gravity
        let userAccel = motion.userAcceleration
        let sample = gcMotionToWire(
            rotationRateRad: haveGyro ? MotionAxes(x: rate.x, y: rate.y, z: rate.z) : .zero,
            gravity: haveAccel ? MotionAxes(x: gravity.x, y: gravity.y, z: gravity.z) : .zero,
            userAccel: haveAccel ? MotionAxes(x: userAccel.x, y: userAccel.y, z: userAccel.z) : .zero
        )
        feed.publishMotion(sample)
    }

    static func pushTouchpad(touchpad: TouchpadInputs, gate: PadGate, feed: PadFeed) {
        guard gate.forwards(.standard) else { return }
        let finger0Active = touchpad.primary.xAxis.value != 0 || touchpad.primary.yAxis.value != 0
        let finger1Active = touchpad.secondary.xAxis.value != 0 || touchpad.secondary.yAxis.value != 0
        let position0 = gcTouchpadAxisToWire(x: touchpad.primary.xAxis.value, y: touchpad.primary.yAxis.value)
        let position1 = gcTouchpadAxisToWire(x: touchpad.secondary.xAxis.value, y: touchpad.secondary.yAxis.value)
        let ids = feed.advanceTouchIds(finger0Active: finger0Active, finger1Active: finger1Active)
        let sample = TouchpadSample(
            finger0: TouchpadFinger(active: finger0Active, id: ids.finger0, x: position0.x, y: position0.y),
            finger1: TouchpadFinger(active: finger1Active, id: ids.finger1, x: position1.x, y: position1.y),
            buttonPressed: touchpad.button.isPressed
        )
        feed.publishTouchpad(sample)
    }

    static func play(_ effect: DualSenseTriggerEffect, on trigger: GCDualSenseAdaptiveTrigger) {
        switch effect {
        case .off:
            trigger.setModeOff()
        case let .feedback(startPosition, strength):
            trigger.setModeFeedbackWithStartPosition(startPosition, resistiveStrength: strength)
        case let .positionalFeedback(strengths):
            trigger.setModeFeedback(resistiveStrengths: positionalStrengths(strengths))
        case let .weapon(startPosition, endPosition, strength):
            trigger.setModeWeaponWithStartPosition(startPosition, endPosition: endPosition, resistiveStrength: strength)
        case let .vibration(startPosition, amplitude, frequency):
            trigger.setModeVibrationWithStartPosition(startPosition, amplitude: amplitude, frequency: frequency)
        case let .positionalVibration(amplitudes, frequency):
            trigger.setModeVibration(amplitudes: positionalAmplitudes(amplitudes), frequency: frequency)
        }
    }

    static func positionalStrengths(_ values: [Float]) -> GCDualSenseAdaptiveTrigger.PositionalResistiveStrengths {
        var out = GCDualSenseAdaptiveTrigger.PositionalResistiveStrengths()
        withUnsafeMutableBytes(of: &out.values) { raw in
            let zones = raw.bindMemory(to: Float.self)
            for (index, value) in values.prefix(zones.count).enumerated() {
                zones[index] = value
            }
        }
        return out
    }

    static func positionalAmplitudes(_ values: [Float]) -> GCDualSenseAdaptiveTrigger.PositionalAmplitudes {
        var out = GCDualSenseAdaptiveTrigger.PositionalAmplitudes()
        withUnsafeMutableBytes(of: &out.values) { raw in
            let zones = raw.bindMemory(to: Float.self)
            for (index, value) in values.prefix(zones.count).enumerated() {
                zones[index] = value
            }
        }
        return out
    }

    static func playerIndex(for player: Int) -> GCControllerPlayerIndex {
        switch player {
        case 1: .index1
        case 2: .index2
        case 3: .index3
        case 4: .index4
        default: .indexUnset
        }
    }

    static func player(for index: GCControllerPlayerIndex) -> Int {
        switch index {
        case .index1: 1
        case .index2: 2
        case .index3: 3
        case .index4: 4
        case .indexUnset: 0
        @unknown default: 0
        }
    }

    static func controllerBattery(level: Float, state: GCDeviceBattery.State) -> PadBattery? {
        guard level >= 0 else { return nil }
        let percent: UInt8 = level > 1 ? 100 : UInt8(clamping: Int((level * 100.0).rounded()))
        return PadBattery(level: percent, status: batteryStatus(state))
    }

    static func batteryStatus(_ state: GCDeviceBattery.State) -> BatteryStatus {
        switch state {
        case .unknown: .unknown
        case .discharging: .discharging
        case .charging: .charging
        case .full: .full
        @unknown default: .unknown
        }
    }
}
