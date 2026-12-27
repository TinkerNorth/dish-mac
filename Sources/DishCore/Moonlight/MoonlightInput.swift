// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.
//
// The decrypted control-stream plaintext of every message the dish sends a
// Moonlight host. Each begins with the control header `[type u16][len u16]`;
// an INPUT_DATA message continues with `[data size u32 BIG-endian][input
// type u32]` and the struct body. Sealing and ENet framing happen elsewhere.

import Foundation

public enum MoonlightInput {
    /// One pad's state as CONTROLLER_MULTI carries it. `buttons` is the full
    /// 32-bit field, split on the wire into its low and high words; a pad
    /// whose bit is cleared from `activeMask` is being unplugged.
    public struct PadFrame: Equatable, Sendable {
        public var controller: UInt8
        public var activeMask: UInt16
        public var buttons: UInt32
        public var leftTrigger: UInt8
        public var rightTrigger: UInt8
        public var leftX: Int16
        public var leftY: Int16
        public var rightX: Int16
        public var rightY: Int16

        public init(
            controller: UInt8,
            activeMask: UInt16,
            buttons: UInt32 = 0,
            leftTrigger: UInt8 = 0,
            rightTrigger: UInt8 = 0,
            leftX: Int16 = 0,
            leftY: Int16 = 0,
            rightX: Int16 = 0,
            rightY: Int16 = 0
        ) {
            self.controller = controller
            self.activeMask = activeMask
            self.buttons = buttons
            self.leftTrigger = leftTrigger
            self.rightTrigger = rightTrigger
            self.leftX = leftX
            self.leftY = leftY
            self.rightX = rightX
            self.rightY = rightY
        }
    }

    /// Which pad turned up, what the host should emulate it as, what it can do.
    public struct PadArrival: Equatable, Sendable {
        public var controller: UInt8
        public var type: UInt8
        public var capabilities: UInt8
        public var supportedButtons: UInt32

        public init(controller: UInt8, type: UInt8, capabilities: UInt8, supportedButtons: UInt32) {
            self.controller = controller
            self.type = type
            self.capabilities = capabilities
            self.supportedButtons = supportedButtons
        }
    }

    public static func controllerMulti(_ frame: PadFrame) -> Data {
        var writer = beginInput(length: MoonlightProtocol.controllerMultiLength, type: MoonlightInputType.controllerMulti)
        writer.u16LE(MoonlightProtocol.multiHeaderWord)
        writer.u16LE(UInt16(frame.controller))
        writer.u16LE(frame.activeMask)
        writer.u16LE(MoonlightProtocol.multiMidWord)
        writer.u16LE(UInt16(truncatingIfNeeded: frame.buttons))
        writer.u8(frame.leftTrigger)
        writer.u8(frame.rightTrigger)
        writer.i16LE(frame.leftX)
        writer.i16LE(frame.leftY)
        writer.i16LE(frame.rightX)
        writer.i16LE(frame.rightY)
        writer.u16LE(MoonlightProtocol.multiTailWordA)
        writer.u16LE(UInt16(truncatingIfNeeded: frame.buttons >> 16))
        writer.u16LE(MoonlightProtocol.multiTailWordB)
        return writer.data
    }

    /// The body is eight bytes: a reserved byte follows the capabilities so
    /// the button mask sits at offset 4, where the host's aligned struct
    /// reads it. Seven bytes made a live host read `capabilities [FF03]`.
    public static func controllerArrival(_ arrival: PadArrival) -> Data {
        var writer = beginInput(length: MoonlightProtocol.controllerArrivalLength, type: MoonlightInputType.controllerArrival)
        writer.u8(arrival.controller)
        writer.u8(arrival.type)
        writer.u8(arrival.capabilities)
        writer.u8(0)
        writer.u32LE(arrival.supportedButtons)
        return writer.data
    }

    /// One pointer on the emulated pad's touch surface; `x` and `y` are
    /// normalized 0...1, `pressure` 1 for a solid contact.
    public static func controllerTouch(controller: UInt8, event: UInt8, pointerId: UInt32, x: Float, y: Float, pressure: Float) -> Data {
        var writer = beginInput(length: MoonlightProtocol.controllerTouchLength, type: MoonlightInputType.controllerTouch)
        writer.u8(controller)
        writer.u8(event)
        writer.u16LE(0)
        writer.u32LE(pointerId)
        writer.f32LE(x)
        writer.f32LE(y)
        writer.f32LE(pressure)
        return writer.data
    }

    /// One IMU sample in the wire's units: gyro in degrees per second,
    /// accelerometer in metres per second squared.
    public static func controllerMotion(controller: UInt8, type: UInt8, x: Float, y: Float, z: Float) -> Data {
        var writer = beginInput(length: MoonlightProtocol.controllerMotionLength, type: MoonlightInputType.controllerMotion)
        writer.u8(controller)
        writer.u8(type)
        writer.u16LE(0)
        writer.f32LE(x)
        writer.f32LE(y)
        writer.f32LE(z)
        return writer.data
    }

    public static func controllerBattery(controller: UInt8, state: UInt8, percentage: UInt8) -> Data {
        var writer = beginInput(length: MoonlightProtocol.controllerBatteryLength, type: MoonlightInputType.controllerBattery)
        writer.u8(controller)
        writer.u8(state)
        writer.u8(percentage)
        writer.u8(0)
        return writer.data
    }

    /// The mouse deltas are the protocol's other big-endian fields.
    public static func mouseMoveRel(deltaX: Int16, deltaY: Int16) -> Data {
        var writer = beginInput(length: MoonlightProtocol.mouseMoveRelLength, type: MoonlightInputType.mouseMoveRel)
        writer.i16BE(deltaX)
        writer.i16BE(deltaY)
        return writer.data
    }

    /// Absolute pointer position in reference viewport coordinates (`0x00000005`).
    public static func mouseMoveAbs(x: Int16, y: Int16, referenceWidth: Int16, referenceHeight: Int16) -> Data {
        var writer = beginInput(length: MoonlightProtocol.mouseMoveAbsLength, type: MoonlightInputType.mouseMoveAbs)
        writer.i16BE(x)
        writer.i16BE(y)
        writer.i16BE(0)
        writer.i16BE(referenceWidth)
        writer.i16BE(referenceHeight)
        return writer.data
    }

    public static func mouseButton(down: Bool, button: UInt8) -> Data {
        let type = down ? MoonlightInputType.mouseButtonDown : MoonlightInputType.mouseButtonUp
        var writer = beginInput(length: MoonlightProtocol.mouseButtonLength, type: type)
        writer.u8(button)
        return writer.data
    }

    /// The amount twice, big-endian, then a zero word; 120 per wheel notch,
    /// positive is up.
    public static func mouseScroll(amount: Int16) -> Data {
        var writer = beginInput(length: MoonlightProtocol.mouseScrollLength, type: MoonlightInputType.mouseScroll)
        writer.i16BE(amount)
        writer.i16BE(amount)
        writer.i16BE(0)
        return writer.data
    }

    /// Horizontal scroll (`0x55000003`), big-endian signed amount (120 per notch).
    public static func mouseHScroll(amount: Int16) -> Data {
        var writer = beginInput(length: MoonlightProtocol.mouseHScrollLength, type: MoonlightInputType.mouseHScroll)
        writer.i16BE(amount)
        return writer.data
    }

    /// Keyboard down (`0x00000003`) or up (`0x00000004`) carrying Win32 VK (`0x8000 | vk`).
    public static func keyboard(down: Bool, keyCode: UInt16, modifiers: UInt8, flags: UInt8 = 0) -> Data {
        let type = down ? MoonlightInputType.keyboardDown : MoonlightInputType.keyboardUp
        var writer = beginInput(length: MoonlightProtocol.keyboardLength, type: type)
        writer.u8(flags)
        writer.u16LE(keyCode | 0x8000)
        writer.u8(modifiers)
        writer.u16LE(0)
        writer.u16LE(0)
        return writer.data
    }

    /// UTF-8 composed text input (`0x00000017`, truncated cleanly at 32 UTF-8 bytes).
    public static func utf8Text(_ text: String) -> Data {
        let bytes = Array(text.utf8.prefix(MoonlightProtocol.maxUtf8TextBytes))
        let total = MoonlightProtocol.controlHeaderLength + 8 + bytes.count
        var writer = beginInput(length: total, type: MoonlightInputType.utf8Text)
        writer.append(Data(bytes))
        return writer.data
    }

    /// Touch input (`0x55000001`) normalized `[0, 1]`.
    public static func touchInput(
        eventType: UInt8,
        pointerId: UInt32,
        x: Float,
        y: Float,
        pressure: Float,
        contactAreaMajor: Float = 0,
        contactAreaMinor: Float = 0,
        rotation: UInt16 = 0
    ) -> Data {
        var writer = beginInput(length: MoonlightProtocol.touchInputLength, type: MoonlightInputType.touch)
        writer.u8(eventType)
        writer.u8(0)
        writer.u16LE(rotation)
        writer.u32LE(pointerId)
        writer.f32LE(x)
        writer.f32LE(y)
        writer.f32LE(pressure)
        writer.f32LE(contactAreaMajor)
        writer.f32LE(contactAreaMinor)
        return writer.data
    }

    /// Pen/stylus input (`0x55000002`) normalized `[0, 1]`.
    public static func penInput(
        eventType: UInt8,
        toolType: UInt8,
        penButtons: UInt8,
        x: Float,
        y: Float,
        pressure: Float,
        rotation: UInt16 = 0,
        tilt: UInt8 = 0
    ) -> Data {
        var writer = beginInput(length: MoonlightProtocol.penInputLength, type: MoonlightInputType.pen)
        writer.u8(eventType)
        writer.u8(toolType)
        writer.u8(penButtons)
        writer.u8(0)
        writer.f32LE(x)
        writer.f32LE(y)
        writer.f32LE(pressure)
        writer.f32LE(0)
        writer.f32LE(0)
        writer.u16LE(rotation)
        writer.u8(tilt)
        writer.u8(0)
        return writer.data
    }

    /// Video IDR keyframe request (`0x0302`).
    public static func requestIdr() -> Data {
        var writer = ByteWriter(capacity: MoonlightProtocol.requestIdrLength)
        writer.u16LE(MoonlightProtocol.packetRequestIdr)
        writer.u16LE(0)
        return writer.data
    }

    /// Video reference frame invalidation (`0x0301`).
    public static func invalidateReferenceFrames(firstFrame: UInt64, lastFrame: UInt64) -> Data {
        var writer = ByteWriter(capacity: MoonlightProtocol.refFrameInvalidationLength)
        writer.u16LE(MoonlightProtocol.packetRefFrameInvalidation)
        writer.u16LE(16)
        writer.u64LE(firstFrame)
        writer.u64LE(lastFrame)
        return writer.data
    }

    /// Fields for video frame FEC status / long-term reference acknowledgement (`0x5502`).
    public struct FrameFecStatus: Equatable, Sendable {
        public var frameIndex: UInt32
        public var highestReceivedSeq: UInt16
        public var nextContiguousSeq: UInt16
        public var missingPacketsBeforeHighest: UInt16
        public var totalDataPackets: UInt16
        public var totalParityPackets: UInt16
        public var receivedDataPackets: UInt16
        public var receivedParityPackets: UInt16
        public var fecPercentage: UInt8
        public var multiFecBlockIndex: UInt8

        public init(
            frameIndex: UInt32,
            highestReceivedSeq: UInt16,
            nextContiguousSeq: UInt16,
            missingPacketsBeforeHighest: UInt16,
            totalDataPackets: UInt16,
            totalParityPackets: UInt16,
            receivedDataPackets: UInt16,
            receivedParityPackets: UInt16,
            fecPercentage: UInt8,
            multiFecBlockIndex: UInt8
        ) {
            self.frameIndex = frameIndex
            self.highestReceivedSeq = highestReceivedSeq
            self.nextContiguousSeq = nextContiguousSeq
            self.missingPacketsBeforeHighest = missingPacketsBeforeHighest
            self.totalDataPackets = totalDataPackets
            self.totalParityPackets = totalParityPackets
            self.receivedDataPackets = receivedDataPackets
            self.receivedParityPackets = receivedParityPackets
            self.fecPercentage = fecPercentage
            self.multiFecBlockIndex = multiFecBlockIndex
        }
    }

    /// Video frame FEC status / long-term reference acknowledgement (`0x5502`).
    public static func frameFecStatus(_ status: FrameFecStatus) -> Data {
        var writer = ByteWriter(capacity: MoonlightProtocol.frameFecStatusLength)
        writer.u16LE(MoonlightProtocol.packetFrameFecStatus)
        writer.u16LE(UInt16(MoonlightProtocol.frameFecStatusLength - MoonlightProtocol.controlHeaderLength))
        writer.u32LE(status.frameIndex)
        writer.u16LE(status.highestReceivedSeq)
        writer.u16LE(status.nextContiguousSeq)
        writer.u16LE(status.missingPacketsBeforeHighest)
        writer.u16LE(status.totalDataPackets)
        writer.u16LE(status.totalParityPackets)
        writer.u16LE(status.receivedDataPackets)
        writer.u16LE(status.receivedParityPackets)
        writer.u8(status.fecPercentage)
        writer.u8(status.multiFecBlockIndex)
        writer.u32LE(0)
        writer.u32LE(0)
        return writer.data
    }

    /// The keepalive, in the form Wolf captured from a real client: a
    /// four-byte length word of 4 and four zero bytes.
    public static func periodicPing() -> Data {
        var writer = ByteWriter(capacity: MoonlightProtocol.periodicPingLength)
        writer.u16LE(MoonlightProtocol.packetPeriodicPing)
        writer.u16LE(UInt16(MoonlightProtocol.periodicPingLength - MoonlightProtocol.controlHeaderLength))
        writer.u32LE(4)
        writer.u32LE(0)
        return writer.data
    }

    /// The graceful end of a session, reason big-endian.
    public static func termination() -> Data {
        var writer = ByteWriter(capacity: MoonlightProtocol.terminationLength)
        writer.u16LE(MoonlightProtocol.packetTermination)
        writer.u16LE(UInt16(MoonlightProtocol.terminationLength - MoonlightProtocol.controlHeaderLength))
        writer.u32BE(MoonlightProtocol.terminateReasonGraceful)
        return writer.data
    }

    /// The control header and the INPUT_DATA wrapper: the data size counts
    /// from the input type to the end of the message.
    private static func beginInput(length: Int, type: UInt32) -> ByteWriter {
        var writer = ByteWriter(capacity: length)
        writer.u16LE(MoonlightProtocol.packetInputData)
        writer.u16LE(UInt16(length - MoonlightProtocol.controlHeaderLength))
        writer.u32BE(UInt32(length - MoonlightProtocol.controlHeaderLength - 4))
        writer.u32LE(type)
        return writer
    }
}
