// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Foundation

/// Static ST 2086 + CTA-861.3 mastering metadata carried by `0x010E` HDR Mode.
public struct MoonlightHdrMetadata: Equatable, Sendable {
    public var redX: UInt16
    public var redY: UInt16
    public var greenX: UInt16
    public var greenY: UInt16
    public var blueX: UInt16
    public var blueY: UInt16
    public var whitePointX: UInt16
    public var whitePointY: UInt16
    public var maxDisplayLuminance: UInt16
    public var minDisplayLuminance: UInt16
    public var maxContentLightLevel: UInt16
    public var maxFrameAverageLightLevel: UInt16

    public init(
        redX: UInt16 = 0,
        redY: UInt16 = 0,
        greenX: UInt16 = 0,
        greenY: UInt16 = 0,
        blueX: UInt16 = 0,
        blueY: UInt16 = 0,
        whitePointX: UInt16 = 0,
        whitePointY: UInt16 = 0,
        maxDisplayLuminance: UInt16 = 0,
        minDisplayLuminance: UInt16 = 0,
        maxContentLightLevel: UInt16 = 0,
        maxFrameAverageLightLevel: UInt16 = 0
    ) {
        self.redX = redX
        self.redY = redY
        self.greenX = greenX
        self.greenY = greenY
        self.blueX = blueX
        self.blueY = blueY
        self.whitePointX = whitePointX
        self.whitePointY = whitePointY
        self.maxDisplayLuminance = maxDisplayLuminance
        self.minDisplayLuminance = minDisplayLuminance
        self.maxContentLightLevel = maxContentLightLevel
        self.maxFrameAverageLightLevel = maxFrameAverageLightLevel
    }
}

/// What a host says on the control stream, decoded from the plaintext. Every
/// field is little-endian but the termination reason.
public enum MoonlightEvent: Equatable, Sendable {
    /// RUMBLE_DATA: an unused u32, then the pad, low and high motors.
    case rumble(controller: UInt16, low: UInt16, high: UInt16)
    /// RUMBLE_TRIGGERS: the pad, left and right trigger motors.
    case rumbleTriggers(controller: UInt16, left: UInt16, right: UInt16)
    /// MOTION_EVENT: start (or, at rate 0, stop) sending this motion type.
    case motionRequest(controller: UInt16, rateHz: UInt16, type: UInt8)
    /// RGB_LED: the pad's lamp colour.
    case rgbLed(controller: UInt16, red: UInt8, green: UInt8, blue: UInt8)
    /// `0x5503`: DualSense adaptive trigger raw 11-byte command blocks.
    case adaptiveTriggers(
        controller: UInt16,
        eventFlags: UInt8,
        typeLeft: UInt8,
        typeRight: UInt8,
        left: Data,
        right: Data
    )
    /// `0x5504`: Controller player indicator LEDs bitmask.
    case playerLeds(controller: UInt16, mask: UInt8)
    /// `0x010E`: Dynamic HDR10 mode transition + optional ST 2086 metadata.
    case hdrMode(enabled: Bool, metadata: MoonlightHdrMetadata?)
    /// TERMINATION: the host is ending the session; nothing is recoverable after it.
    case termination(reason: UInt32)
    /// A type this client does not act on, the host's ping echo among them.
    case unknown(type: UInt16)
}

/// Nil when the buffer cannot hold the header, or a known type's body is
/// shorter than its fields: the advertised length is never trusted to
/// index past the end.
public func decodeMoonlightEvent(_ plaintext: Data) -> MoonlightEvent? {
    var reader = ByteReader(plaintext)
    guard let type = reader.u16LE(), reader.u16LE() != nil else { return nil }
    switch type {
    case MoonlightProtocol.eventRumbleData:
        guard reader.skip(4), let controller = reader.u16LE(), let low = reader.u16LE(), let high = reader.u16LE() else { return nil }
        return .rumble(controller: controller, low: low, high: high)
    case MoonlightProtocol.eventRumbleTriggers:
        guard let controller = reader.u16LE(), let left = reader.u16LE(), let right = reader.u16LE() else { return nil }
        return .rumbleTriggers(controller: controller, left: left, right: right)
    case MoonlightProtocol.eventMotion:
        guard let controller = reader.u16LE(), let rate = reader.u16LE(), let motionType = reader.u8() else { return nil }
        return .motionRequest(controller: controller, rateHz: rate, type: motionType)
    case MoonlightProtocol.eventRgbLed:
        guard let controller = reader.u16LE(), let red = reader.u8(), let green = reader.u8(), let blue = reader.u8() else { return nil }
        return .rgbLed(controller: controller, red: red, green: green, blue: blue)
    case MoonlightProtocol.eventAdaptiveTriggers:
        return decodeAdaptiveTriggers(&reader)
    case MoonlightProtocol.eventPlayerLeds:
        guard let controller = reader.u16LE(), let mask = reader.u8() else { return nil }
        return .playerLeds(controller: controller, mask: mask)
    case MoonlightProtocol.eventHdrMode:
        return decodeHdrMode(&reader)
    case MoonlightProtocol.packetTermination, MoonlightProtocol.packetTerminationLegacy:
        guard let reason = reader.u32BE() else { return nil }
        return .termination(reason: reason)
    default:
        return .unknown(type: type)
    }
}

private func decodeAdaptiveTriggers(_ reader: inout ByteReader) -> MoonlightEvent? {
    guard let controller = reader.u16LE(),
          let eventFlags = reader.u8(),
          let typeLeft = reader.u8(),
          let typeRight = reader.u8(),
          let left = reader.take(10),
          let right = reader.take(10) else { return nil }
    var leftBlock = Data([typeLeft])
    leftBlock.append(left)
    var rightBlock = Data([typeRight])
    rightBlock.append(right)
    return .adaptiveTriggers(
        controller: controller,
        eventFlags: eventFlags,
        typeLeft: typeLeft,
        typeRight: typeRight,
        left: leftBlock,
        right: rightBlock
    )
}

private func decodeHdrMode(_ reader: inout ByteReader) -> MoonlightEvent? {
    guard let enabledByte = reader.u8() else { return nil }
    let enabled = enabledByte != 0
    // Optional 24-byte ST 2086 + CTA-861.3 mastering metadata (12 x u16 LE) after 1-byte enabled flag.
    guard let rX = reader.u16LE(), let rY = reader.u16LE(),
          let gX = reader.u16LE(), let gY = reader.u16LE(),
          let bX = reader.u16LE(), let bY = reader.u16LE(),
          let wX = reader.u16LE(), let wY = reader.u16LE(),
          let maxLum = reader.u16LE(), let minLum = reader.u16LE(),
          let maxCll = reader.u16LE(), let maxFall = reader.u16LE() else
    {
        return .hdrMode(enabled: enabled, metadata: nil)
    }
    return .hdrMode(
        enabled: enabled,
        metadata: MoonlightHdrMetadata(
            redX: rX,
            redY: rY,
            greenX: gX,
            greenY: gY,
            blueX: bX,
            blueY: bY,
            whitePointX: wX,
            whitePointY: wY,
            maxDisplayLuminance: maxLum,
            minDisplayLuminance: minLum,
            maxContentLightLevel: maxCll,
            maxFrameAverageLightLevel: maxFall
        )
    )
}
