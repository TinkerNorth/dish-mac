// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.
//
// Additive Protocol 7 UDP 9876 wire encoders & decoders (`0x0016` v7 24-byte
// pointer extension and `0x0019`–`0x0020` keyboard, text, absolute/relative
// pointer, touch, pen, clipboard, and session-mode sync) plus macOS virtual
// keyCode -> USB HID Usage Page 0x07 and USB HID -> Win32 VK tables.

import Foundation

public struct KeyboardFlags: OptionSet, Sendable, Equatable, Hashable {
    public let rawValue: UInt8

    public init(rawValue: UInt8) {
        self.rawValue = rawValue
    }

    public static let keyDown = KeyboardFlags(rawValue: 0x01)
    public static let autoRepeat = KeyboardFlags(rawValue: 0x02)
    public static let releaseAllKeys = KeyboardFlags(rawValue: 0x04)
}

public struct HidModifierMask: OptionSet, Sendable, Equatable, Hashable {
    public let rawValue: UInt8

    public init(rawValue: UInt8) {
        self.rawValue = rawValue
    }

    public static let leftControl = HidModifierMask(rawValue: 0x01)
    public static let leftShift = HidModifierMask(rawValue: 0x02)
    public static let leftAlt = HidModifierMask(rawValue: 0x04)
    public static let leftMeta = HidModifierMask(rawValue: 0x08)
    public static let rightControl = HidModifierMask(rawValue: 0x10)
    public static let rightShift = HidModifierMask(rawValue: 0x20)
    public static let rightAlt = HidModifierMask(rawValue: 0x40)
    public static let rightMeta = HidModifierMask(rawValue: 0x80)
}

public struct PointerButtonMask: OptionSet, Sendable, Equatable, Hashable {
    public let rawValue: UInt8

    public init(rawValue: UInt8) {
        self.rawValue = rawValue
    }

    public static let left = PointerButtonMask(rawValue: 0x01)
    public static let right = PointerButtonMask(rawValue: 0x02)
    public static let middle = PointerButtonMask(rawValue: 0x04)
    public static let back = PointerButtonMask(rawValue: 0x08)
    public static let forward = PointerButtonMask(rawValue: 0x10)
}

public struct KeyboardPacket: Equatable, Sendable {
    public var hidUsage: UInt16
    public var flags: KeyboardFlags
    public var modifiers: HidModifierMask
    public var seq: UInt16
    public var eventTimeUs: UInt32

    public init(
        hidUsage: UInt16,
        flags: KeyboardFlags,
        modifiers: HidModifierMask = [],
        seq: UInt16 = 0,
        eventTimeUs: UInt32 = 0
    ) {
        self.hidUsage = hidUsage
        self.flags = flags
        self.modifiers = modifiers
        self.seq = seq
        self.eventTimeUs = eventTimeUs
    }
}

public struct PointerAbsPacket: Equatable, Sendable {
    public var normX: UInt16
    public var normY: UInt16
    public var buttons: PointerButtonMask
    public var flags: UInt8
    public var wheelV: Int16
    public var wheelH: Int16
    public var seq: UInt16
    public var eventTimeUs: UInt32

    public init(
        normX: UInt16,
        normY: UInt16,
        buttons: PointerButtonMask = [],
        flags: UInt8 = 0x07,
        wheelV: Int16 = 0,
        wheelH: Int16 = 0,
        seq: UInt16 = 0,
        eventTimeUs: UInt32 = 0
    ) {
        self.normX = normX
        self.normY = normY
        self.buttons = buttons
        self.flags = flags
        self.wheelV = wheelV
        self.wheelH = wheelH
        self.seq = seq
        self.eventTimeUs = eventTimeUs
    }
}

public struct PointerRelPacket: Equatable, Sendable {
    public var dx: Int16
    public var dy: Int16
    public var buttons: PointerButtonMask
    public var flags: UInt8
    public var wheelV: Int16
    public var wheelH: Int16
    public var eventTimeUs: UInt32

    public init(
        dx: Int16,
        dy: Int16,
        buttons: PointerButtonMask = [],
        flags: UInt8 = 0x03,
        wheelV: Int16 = 0,
        wheelH: Int16 = 0,
        eventTimeUs: UInt32 = 0
    ) {
        self.dx = dx
        self.dy = dy
        self.buttons = buttons
        self.flags = flags
        self.wheelV = wheelV
        self.wheelH = wheelH
        self.eventTimeUs = eventTimeUs
    }
}

public struct TouchContactV7: Equatable, Sendable {
    public var pointerId: UInt32
    public var eventType: UInt8
    public var rotationDeg: UInt8
    public var normX: UInt16
    public var normY: UInt16
    public var pressure: UInt16
    public var contactRadius: UInt16

    public init(
        pointerId: UInt32,
        eventType: UInt8,
        rotationDeg: UInt8 = 0xFF,
        normX: UInt16,
        normY: UInt16,
        pressure: UInt16 = 0,
        contactRadius: UInt16 = 0
    ) {
        self.pointerId = pointerId
        self.eventType = eventType
        self.rotationDeg = rotationDeg
        self.normX = normX
        self.normY = normY
        self.pressure = pressure
        self.contactRadius = contactRadius
    }
}

public struct PenPacketV7: Equatable, Sendable {
    public var eventType: UInt8
    public var toolAndBtns: UInt8
    public var normX: UInt16
    public var normY: UInt16
    public var pressure: UInt16
    public var tiltXDeg: Int16
    public var tiltYDeg: Int16
    public var rotationDeg: UInt16
    public var eventTimeUs: UInt32

    public init(
        eventType: UInt8,
        toolAndBtns: UInt8,
        normX: UInt16,
        normY: UInt16,
        pressure: UInt16 = 0,
        tiltXDeg: Int16 = 0x7FFF,
        tiltYDeg: Int16 = 0x7FFF,
        rotationDeg: UInt16 = 0xFFFF,
        eventTimeUs: UInt32 = 0
    ) {
        self.eventType = eventType
        self.toolAndBtns = toolAndBtns
        self.normX = normX
        self.normY = normY
        self.pressure = pressure
        self.tiltXDeg = tiltXDeg
        self.tiltYDeg = tiltYDeg
        self.rotationDeg = rotationDeg
        self.eventTimeUs = eventTimeUs
    }
}

public struct ClipboardChunkPacket: Equatable, Sendable {
    public var transferId: UInt32
    public var chunkIdx: UInt16
    public var chunkTotal: UInt16
    public var flags: UInt8
    public var mimeType: UInt8
    public var utf8Chunk: Data

    public init(
        transferId: UInt32,
        chunkIdx: UInt16,
        chunkTotal: UInt16,
        flags: UInt8 = 0,
        mimeType: UInt8 = 0,
        utf8Chunk: Data = Data()
    ) {
        self.transferId = transferId
        self.chunkIdx = chunkIdx
        self.chunkTotal = chunkTotal
        self.flags = flags
        self.mimeType = mimeType
        self.utf8Chunk = utf8Chunk
    }
}

public enum SessionModeSyncReason: UInt8, Sendable, Equatable {
    case autoApp = 0
    case userOverride = 1
    case gameLaunched = 2
    case gameExited = 3
}

public struct SessionModePacket: Equatable, Sendable {
    public var mode: ScreenSessionMode
    public var reason: SessionModeSyncReason
    public var flags: UInt16
    public var screenEpoch: UInt32

    public init(
        mode: ScreenSessionMode,
        reason: SessionModeSyncReason = .userOverride,
        flags: UInt16 = 0,
        screenEpoch: UInt32 = 0
    ) {
        self.mode = mode
        self.reason = reason
        self.flags = flags
        self.screenEpoch = screenEpoch
    }

    public var cursorSeparate: Bool {
        (flags & 0x0001) != 0
    }

    public var hdrActive: Bool {
        (flags & 0x0002) != 0
    }
}

/// Pure Protocol 7 UDP 9876 payload encoders and decoders.
public enum Protocol7Wire {

    /// `0x0016` v7 length-extended session pointer (`24 B`: appends `scrollH` + `eventTimeUs`).
    public static func encodeSessionPointerV7(
        sample: TouchpadSample,
        eventTimeMs: UInt32,
        scrollV: Int16 = 0,
        scrollH: Int16 = 0,
        eventTimeUs: UInt32 = 0
    ) -> Data {
        var out = Data(count: ProtocolConstants.pointerPayloadBytesV7)
        out.withUnsafeMutableBytes { buf in
            writeSessionPointerV7(
                sample: sample,
                eventTimeMs: eventTimeMs,
                scrollV: scrollV,
                scrollH: scrollH,
                eventTimeUs: eventTimeUs,
                into: buf
            )
        }
        return out
    }

    public static func writeSessionPointerV7(
        sample: TouchpadSample,
        eventTimeMs: UInt32,
        scrollV: Int16,
        scrollH: Int16,
        eventTimeUs: UInt32,
        into out: UnsafeMutableRawBufferPointer
    ) {
        Encoders.writeSessionPointerPayload(sample: sample, eventTimeMs: eventTimeMs, scrollV: scrollV, into: out)
        Encoders.storeLE16(scrollH, into: out, at: 18)
        Encoders.storeLE32(eventTimeUs, into: out, at: 20)
    }

    /// `0x0019 MSG_KEYBOARD` (`10 B`).
    public static func writeKeyboard(_ packet: KeyboardPacket, into out: UnsafeMutableRawBufferPointer) {
        storeU16LE(packet.hidUsage, into: out, at: 0)
        out[2] = packet.flags.rawValue
        out[3] = packet.modifiers.rawValue
        storeU16LE(packet.seq, into: out, at: 4)
        Encoders.storeLE32(packet.eventTimeUs, into: out, at: 6)
    }

    public static func encodeKeyboard(_ packet: KeyboardPacket) -> Data {
        var out = Data(count: ProtocolConstants.keyboardPayloadBytes)
        out.withUnsafeMutableBytes { writeKeyboard(packet, into: $0) }
        return out
    }

    /// `0x001A MSG_TEXT` (`4 + N B`, `1 <= N <= 256`).
    public static func encodeText(seq: UInt16, text: String) -> Data? {
        let utf8 = Data(text.utf8)
        guard !utf8.isEmpty, utf8.count <= ProtocolConstants.textMaxUtf8Bytes, !utf8.contains(0) else { return nil }
        var out = Data(count: ProtocolConstants.textHeaderBytes + utf8.count)
        out.withUnsafeMutableBytes { buf in
            storeU16LE(seq, into: buf, at: 0)
            storeU16LE(UInt16(utf8.count), into: buf, at: 2)
        }
        out.replaceSubrange(ProtocolConstants.textHeaderBytes ..< out.count, with: utf8)
        return out
    }

    /// `0x001B MSG_POINTER_ABS` (`16 B`).
    public static func writePointerAbs(_ packet: PointerAbsPacket, into out: UnsafeMutableRawBufferPointer) {
        storeU16LE(packet.normX, into: out, at: 0)
        storeU16LE(packet.normY, into: out, at: 2)
        out[4] = packet.buttons.rawValue
        out[5] = packet.flags
        Encoders.storeLE16(packet.wheelV, into: out, at: 6)
        Encoders.storeLE16(packet.wheelH, into: out, at: 8)
        storeU16LE(packet.seq, into: out, at: 10)
        Encoders.storeLE32(packet.eventTimeUs, into: out, at: 12)
    }

    public static func encodePointerAbs(_ packet: PointerAbsPacket) -> Data {
        var out = Data(count: ProtocolConstants.pointerAbsPayloadBytes)
        out.withUnsafeMutableBytes { writePointerAbs(packet, into: $0) }
        return out
    }

    /// `0x001C MSG_POINTER_REL` (`14 B`).
    public static func writePointerRel(_ packet: PointerRelPacket, into out: UnsafeMutableRawBufferPointer) {
        Encoders.storeLE16(packet.dx, into: out, at: 0)
        Encoders.storeLE16(packet.dy, into: out, at: 2)
        out[4] = packet.buttons.rawValue
        out[5] = packet.flags
        Encoders.storeLE16(packet.wheelV, into: out, at: 6)
        Encoders.storeLE16(packet.wheelH, into: out, at: 8)
        Encoders.storeLE32(packet.eventTimeUs, into: out, at: 10)
    }

    public static func encodePointerRel(_ packet: PointerRelPacket) -> Data {
        var out = Data(count: ProtocolConstants.pointerRelPayloadBytes)
        out.withUnsafeMutableBytes { writePointerRel(packet, into: $0) }
        return out
    }

    /// `0x001D MSG_TOUCH` (`4 + 14*N B`).
    public static func encodeTouch(contacts: [TouchContactV7], displayTarget: UInt8 = 0) -> Data? {
        let clamped = Array(contacts.prefix(ProtocolConstants.touchMaxContacts))
        guard !clamped.isEmpty else { return nil }
        let total = ProtocolConstants.touchHeaderBytes + clamped.count * ProtocolConstants.touchContactBytes
        var out = Data(count: total)
        out.withUnsafeMutableBytes { buf in
            buf[0] = UInt8(clamped.count)
            buf[1] = displayTarget & 0x0F
            buf[2] = 0
            buf[3] = 0
            for (idx, contact) in clamped.enumerated() {
                let off = ProtocolConstants.touchHeaderBytes + idx * ProtocolConstants.touchContactBytes
                Encoders.storeLE32(contact.pointerId, into: buf, at: off)
                buf[off + 4] = contact.eventType
                buf[off + 5] = contact.rotationDeg
                storeU16LE(contact.normX, into: buf, at: off + 6)
                storeU16LE(contact.normY, into: buf, at: off + 8)
                storeU16LE(contact.pressure, into: buf, at: off + 10)
                storeU16LE(contact.contactRadius, into: buf, at: off + 12)
            }
        }
        return out
    }

    /// `0x001E MSG_PEN` (`18 B`).
    public static func encodePen(_ packet: PenPacketV7) -> Data {
        var out = Data(count: ProtocolConstants.penPayloadBytes)
        out.withUnsafeMutableBytes { buf in
            buf[0] = packet.eventType
            buf[1] = packet.toolAndBtns
            storeU16LE(packet.normX, into: buf, at: 2)
            storeU16LE(packet.normY, into: buf, at: 4)
            storeU16LE(packet.pressure, into: buf, at: 6)
            Encoders.storeLE16(packet.tiltXDeg, into: buf, at: 8)
            Encoders.storeLE16(packet.tiltYDeg, into: buf, at: 10)
            storeU16LE(packet.rotationDeg, into: buf, at: 12)
            Encoders.storeLE32(packet.eventTimeUs, into: buf, at: 14)
        }
        return out
    }

    /// `0x001F MSG_CLIPBOARD` (`10 + N B`, chunked UTF-8 <= 64 KiB).
    public static func encodeClipboardChunks(transferId: UInt32, text: String) -> [Data] {
        let utf8 = Data(text.utf8)
        guard !utf8.isEmpty, utf8.count <= ProtocolConstants.clipboardMaxTotalBytes else { return [] }
        let chunkSize = ProtocolConstants.clipboardMaxChunkBytes
        let total = (utf8.count + chunkSize - 1) / chunkSize
        var chunks: [Data] = []
        chunks.reserveCapacity(total)
        for idx in 0 ..< total {
            let start = idx * chunkSize
            let end = min(start + chunkSize, utf8.count)
            let slice = utf8[start ..< end]
            var out = Data(count: ProtocolConstants.clipboardHeaderBytes + slice.count)
            out.withUnsafeMutableBytes { buf in
                storeU32BE(transferId, into: buf, at: 0)
                storeU16BE(UInt16(idx), into: buf, at: 4)
                storeU16BE(UInt16(total), into: buf, at: 6)
                buf[8] = 0
                buf[9] = 0
            }
            out.replaceSubrange(ProtocolConstants.clipboardHeaderBytes ..< out.count, with: slice)
            chunks.append(out)
        }
        return chunks
    }

    public static func parseClipboardChunk(_ payload: Data) -> ClipboardChunkPacket? {
        guard payload.count >= ProtocolConstants.clipboardHeaderBytes else { return nil }
        let transferId = UInt32(payload.byte(0)) << 24
            | UInt32(payload.byte(1)) << 16
            | UInt32(payload.byte(2)) << 8
            | UInt32(payload.byte(3))
        let chunkIdx = payload.u16BE(4)
        let chunkTotal = payload.u16BE(6)
        let flags = payload.byte(8)
        let mimeType = payload.byte(9)
        let bodyStart = payload.startIndex + ProtocolConstants.clipboardHeaderBytes
        let chunk = payload.count > ProtocolConstants.clipboardHeaderBytes ? Data(payload[bodyStart...]) : Data()
        guard chunk.count <= ProtocolConstants.clipboardMaxChunkBytes else { return nil }
        return ClipboardChunkPacket(
            transferId: transferId,
            chunkIdx: chunkIdx,
            chunkTotal: chunkTotal,
            flags: flags,
            mimeType: mimeType,
            utf8Chunk: chunk
        )
    }

    /// `0x0020 MSG_SESSION_MODE` (`8 B`, bidirectional).
    public static func encodeSessionMode(_ packet: SessionModePacket) -> Data {
        var out = Data(count: ProtocolConstants.sessionModePayloadBytes)
        out.withUnsafeMutableBytes { writeSessionMode(packet, into: $0) }
        return out
    }

    public static func writeSessionMode(_ packet: SessionModePacket, into out: UnsafeMutableRawBufferPointer) {
        out[0] = packet.mode == .game ? 1 : 0
        out[1] = packet.reason.rawValue
        storeU16BE(packet.flags, into: out, at: 2)
        storeU32BE(packet.screenEpoch, into: out, at: 4)
    }

    public static func parseSessionMode(_ payload: Data) -> SessionModePacket? {
        guard payload.count >= ProtocolConstants.sessionModePayloadBytes else { return nil }
        let mode: ScreenSessionMode = payload.byte(0) == 1 ? .game : .desktop
        let reason = SessionModeSyncReason(rawValue: payload.byte(1)) ?? .autoApp
        let flags = payload.u16BE(2)
        let epoch = UInt32(payload.byte(4)) << 24
            | UInt32(payload.byte(5)) << 16
            | UInt32(payload.byte(6)) << 8
            | UInt32(payload.byte(7))
        return SessionModePacket(mode: mode, reason: reason, flags: flags, screenEpoch: epoch)
    }

    private static func storeU16LE(_ value: UInt16, into out: UnsafeMutableRawBufferPointer, at offset: Int) {
        out[offset] = UInt8(truncatingIfNeeded: value)
        out[offset + 1] = UInt8(truncatingIfNeeded: value >> 8)
    }

    private static func storeU16BE(_ value: UInt16, into out: UnsafeMutableRawBufferPointer, at offset: Int) {
        out[offset] = UInt8(truncatingIfNeeded: value >> 8)
        out[offset + 1] = UInt8(truncatingIfNeeded: value)
    }
}
