// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.
//
// Zero-allocation Moonlight control-stream plaintext writers directly into a
// caller-owned `UnsafeMutableRawBufferPointer` (such as a `MoonlightOutboundSlot`),
// matching the byte layouts of `MoonlightInput`'s `Data`-returning encoders.

import Foundation

package extension MoonlightInput {

    @discardableResult
    static func writeControllerMulti(_ frame: PadFrame, into out: UnsafeMutableRawBufferPointer) -> Int {
        var cursor = RawByteCursor(out)
        cursor.beginInput(length: MoonlightProtocol.controllerMultiLength, type: MoonlightInputType.controllerMulti)
        cursor.u16LE(MoonlightProtocol.multiHeaderWord)
        cursor.u16LE(UInt16(frame.controller))
        cursor.u16LE(frame.activeMask)
        cursor.u16LE(MoonlightProtocol.multiMidWord)
        cursor.u16LE(UInt16(truncatingIfNeeded: frame.buttons))
        cursor.u8(frame.leftTrigger)
        cursor.u8(frame.rightTrigger)
        cursor.i16LE(frame.leftX)
        cursor.i16LE(frame.leftY)
        cursor.i16LE(frame.rightX)
        cursor.i16LE(frame.rightY)
        cursor.u16LE(MoonlightProtocol.multiTailWordA)
        cursor.u16LE(UInt16(truncatingIfNeeded: frame.buttons >> 16))
        cursor.u16LE(MoonlightProtocol.multiTailWordB)
        return cursor.offset
    }

    @discardableResult
    static func writeControllerArrival(_ arrival: PadArrival, into out: UnsafeMutableRawBufferPointer) -> Int {
        var cursor = RawByteCursor(out)
        cursor.beginInput(length: MoonlightProtocol.controllerArrivalLength, type: MoonlightInputType.controllerArrival)
        cursor.u8(arrival.controller)
        cursor.u8(arrival.type)
        cursor.u8(arrival.capabilities)
        cursor.u8(0)
        cursor.u32LE(arrival.supportedButtons)
        return cursor.offset
    }

    @discardableResult
    static func writeControllerTouch(
        controller: UInt8,
        event: UInt8,
        pointerId: UInt32,
        x: Float,
        y: Float,
        pressure: Float,
        into out: UnsafeMutableRawBufferPointer
    ) -> Int {
        var cursor = RawByteCursor(out)
        cursor.beginInput(length: MoonlightProtocol.controllerTouchLength, type: MoonlightInputType.controllerTouch)
        cursor.u8(controller)
        cursor.u8(event)
        cursor.u16LE(0)
        cursor.u32LE(pointerId)
        cursor.f32LE(x)
        cursor.f32LE(y)
        cursor.f32LE(pressure)
        return cursor.offset
    }

    @discardableResult
    static func writeControllerMotion(
        controller: UInt8,
        type: UInt8,
        x: Float,
        y: Float,
        z: Float,
        into out: UnsafeMutableRawBufferPointer
    ) -> Int {
        var cursor = RawByteCursor(out)
        cursor.beginInput(length: MoonlightProtocol.controllerMotionLength, type: MoonlightInputType.controllerMotion)
        cursor.u8(controller)
        cursor.u8(type)
        cursor.u16LE(0)
        cursor.f32LE(x)
        cursor.f32LE(y)
        cursor.f32LE(z)
        return cursor.offset
    }

    @discardableResult
    static func writeControllerBattery(
        controller: UInt8,
        state: UInt8,
        percentage: UInt8,
        into out: UnsafeMutableRawBufferPointer
    ) -> Int {
        var cursor = RawByteCursor(out)
        cursor.beginInput(length: MoonlightProtocol.controllerBatteryLength, type: MoonlightInputType.controllerBattery)
        cursor.u8(controller)
        cursor.u8(state)
        cursor.u8(percentage)
        cursor.u8(0)
        return cursor.offset
    }

    @discardableResult
    static func writeMouseMoveRel(deltaX: Int16, deltaY: Int16, into out: UnsafeMutableRawBufferPointer) -> Int {
        var cursor = RawByteCursor(out)
        cursor.beginInput(length: MoonlightProtocol.mouseMoveRelLength, type: MoonlightInputType.mouseMoveRel)
        cursor.i16BE(deltaX)
        cursor.i16BE(deltaY)
        return cursor.offset
    }

    @discardableResult
    static func writeMouseMoveAbs(
        x: Int16,
        y: Int16,
        referenceWidth: Int16,
        referenceHeight: Int16,
        into out: UnsafeMutableRawBufferPointer
    ) -> Int {
        var cursor = RawByteCursor(out)
        cursor.beginInput(length: MoonlightProtocol.mouseMoveAbsLength, type: MoonlightInputType.mouseMoveAbs)
        cursor.i16BE(x)
        cursor.i16BE(y)
        cursor.i16BE(0)
        cursor.i16BE(referenceWidth)
        cursor.i16BE(referenceHeight)
        return cursor.offset
    }

    @discardableResult
    static func writeMouseButton(down: Bool, button: UInt8, into out: UnsafeMutableRawBufferPointer) -> Int {
        let type = down ? MoonlightInputType.mouseButtonDown : MoonlightInputType.mouseButtonUp
        var cursor = RawByteCursor(out)
        cursor.beginInput(length: MoonlightProtocol.mouseButtonLength, type: type)
        cursor.u8(button)
        return cursor.offset
    }

    @discardableResult
    static func writeMouseScroll(amount: Int16, into out: UnsafeMutableRawBufferPointer) -> Int {
        var cursor = RawByteCursor(out)
        cursor.beginInput(length: MoonlightProtocol.mouseScrollLength, type: MoonlightInputType.mouseScroll)
        cursor.i16BE(amount)
        cursor.i16BE(amount)
        cursor.i16BE(0)
        return cursor.offset
    }

    @discardableResult
    static func writeMouseHScroll(amount: Int16, into out: UnsafeMutableRawBufferPointer) -> Int {
        var cursor = RawByteCursor(out)
        cursor.beginInput(length: MoonlightProtocol.mouseHScrollLength, type: MoonlightInputType.mouseHScroll)
        cursor.i16BE(amount)
        return cursor.offset
    }

    @discardableResult
    static func writeKeyboard(
        down: Bool,
        keyCode: UInt16,
        modifiers: UInt8,
        flags: UInt8 = 0,
        into out: UnsafeMutableRawBufferPointer
    ) -> Int {
        let type = down ? MoonlightInputType.keyboardDown : MoonlightInputType.keyboardUp
        var cursor = RawByteCursor(out)
        cursor.beginInput(length: MoonlightProtocol.keyboardLength, type: type)
        cursor.u8(flags)
        cursor.u16LE(keyCode | 0x8000)
        cursor.u8(modifiers)
        cursor.u16LE(0)
        cursor.u16LE(0)
        return cursor.offset
    }

    @discardableResult
    static func writeUtf8Text(_ text: String, into out: UnsafeMutableRawBufferPointer) -> Int {
        let utf8 = text.utf8
        let byteCount = min(utf8.count, MoonlightProtocol.maxUtf8TextBytes)
        let total = MoonlightProtocol.controlHeaderLength + 8 + byteCount
        var cursor = RawByteCursor(out)
        cursor.beginInput(length: total, type: MoonlightInputType.utf8Text)
        var written = 0
        for byte in utf8 {
            guard written < byteCount else { break }
            cursor.u8(byte)
            written += 1
        }
        return cursor.offset
    }

    @discardableResult
    static func writeRequestIdr(into out: UnsafeMutableRawBufferPointer) -> Int {
        var cursor = RawByteCursor(out)
        cursor.u16LE(MoonlightProtocol.packetRequestIdr)
        cursor.u16LE(0)
        return cursor.offset
    }

    @discardableResult
    static func writeInvalidateReferenceFrames(
        firstFrame: UInt64,
        lastFrame: UInt64,
        into out: UnsafeMutableRawBufferPointer
    ) -> Int {
        var cursor = RawByteCursor(out)
        cursor.u16LE(MoonlightProtocol.packetRefFrameInvalidation)
        cursor.u16LE(16)
        cursor.u64LE(firstFrame)
        cursor.u64LE(lastFrame)
        return cursor.offset
    }

    @discardableResult
    static func writeFrameFecStatus(_ status: FrameFecStatus, into out: UnsafeMutableRawBufferPointer) -> Int {
        var cursor = RawByteCursor(out)
        cursor.u16LE(MoonlightProtocol.packetFrameFecStatus)
        cursor.u16LE(UInt16(MoonlightProtocol.frameFecStatusLength - MoonlightProtocol.controlHeaderLength))
        cursor.u32LE(status.frameIndex)
        cursor.u16LE(status.highestReceivedSeq)
        cursor.u16LE(status.nextContiguousSeq)
        cursor.u16LE(status.missingPacketsBeforeHighest)
        cursor.u16LE(status.totalDataPackets)
        cursor.u16LE(status.totalParityPackets)
        cursor.u16LE(status.receivedDataPackets)
        cursor.u16LE(status.receivedParityPackets)
        cursor.u8(status.fecPercentage)
        cursor.u8(status.multiFecBlockIndex)
        cursor.u32LE(0)
        cursor.u32LE(0)
        return cursor.offset
    }

    @discardableResult
    static func writePeriodicPing(into out: UnsafeMutableRawBufferPointer) -> Int {
        var cursor = RawByteCursor(out)
        cursor.u16LE(MoonlightProtocol.packetPeriodicPing)
        cursor.u16LE(UInt16(MoonlightProtocol.periodicPingLength - MoonlightProtocol.controlHeaderLength))
        cursor.u32LE(4)
        cursor.u32LE(0)
        return cursor.offset
    }

    @discardableResult
    static func writeTermination(into out: UnsafeMutableRawBufferPointer) -> Int {
        var cursor = RawByteCursor(out)
        cursor.u16LE(MoonlightProtocol.packetTermination)
        cursor.u16LE(UInt16(MoonlightProtocol.terminationLength - MoonlightProtocol.controlHeaderLength))
        cursor.u32BE(MoonlightProtocol.terminateReasonGraceful)
        return cursor.offset
    }
}

private struct RawByteCursor {
    let buffer: UnsafeMutableRawBufferPointer
    private(set) var offset = 0

    init(_ buffer: UnsafeMutableRawBufferPointer) {
        self.buffer = buffer
    }

    mutating func beginInput(length: Int, type: UInt32) {
        u16LE(MoonlightProtocol.packetInputData)
        u16LE(UInt16(length - MoonlightProtocol.controlHeaderLength))
        u32BE(UInt32(length - MoonlightProtocol.controlHeaderLength - 4))
        u32LE(type)
    }

    mutating func u8(_ value: UInt8) {
        precondition(offset + 1 <= buffer.count)
        buffer[offset] = value
        offset += 1
    }

    mutating func u16LE(_ value: UInt16) {
        u8(UInt8(truncatingIfNeeded: value))
        u8(UInt8(truncatingIfNeeded: value >> 8))
    }

    mutating func u16BE(_ value: UInt16) {
        u8(UInt8(truncatingIfNeeded: value >> 8))
        u8(UInt8(truncatingIfNeeded: value))
    }

    mutating func u32LE(_ value: UInt32) {
        u8(UInt8(truncatingIfNeeded: value))
        u8(UInt8(truncatingIfNeeded: value >> 8))
        u8(UInt8(truncatingIfNeeded: value >> 16))
        u8(UInt8(truncatingIfNeeded: value >> 24))
    }

    mutating func u32BE(_ value: UInt32) {
        u8(UInt8(truncatingIfNeeded: value >> 24))
        u8(UInt8(truncatingIfNeeded: value >> 16))
        u8(UInt8(truncatingIfNeeded: value >> 8))
        u8(UInt8(truncatingIfNeeded: value))
    }

    mutating func u64LE(_ value: UInt64) {
        u32LE(UInt32(truncatingIfNeeded: value))
        u32LE(UInt32(truncatingIfNeeded: value >> 32))
    }

    mutating func i16LE(_ value: Int16) {
        u16LE(UInt16(bitPattern: value))
    }

    mutating func i16BE(_ value: Int16) {
        u16BE(UInt16(bitPattern: value))
    }

    mutating func f32LE(_ value: Float) {
        u32LE(value.bitPattern)
    }
}
