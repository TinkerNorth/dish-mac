// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.
//
// Binary codecs for all nine protocol-6 media-lane inner messages
// (satellite/docs/contract.md §The media lane / §Reports).

import Foundation

public struct ScreenVideoPacket: Equatable, Sendable {
    public var flags: ScreenVideoFlags
    /// Host capture + GPU convert/wait duration in 10 µs units (0 = unmeasured, 65535 = saturated).
    public var capture10us: UInt16
    public var frame: UInt32
    public var refFrame: UInt32
    public var frameBytes: UInt32
    public var dataShards: UInt16
    public var parityShards: UInt16
    public var shard: UInt16
    /// Host encode duration in 10 µs units (0 = unmeasured, 65535 = saturated).
    public var encode10us: UInt16
    public var sendTimeUs: UInt32
    public var captureAgeUs: UInt32
    public var payload: Data

    public init(
        flags: ScreenVideoFlags,
        capture10us: UInt16 = 0,
        frame: UInt32,
        refFrame: UInt32,
        frameBytes: UInt32,
        dataShards: UInt16,
        parityShards: UInt16,
        shard: UInt16,
        encode10us: UInt16 = 0,
        sendTimeUs: UInt32,
        captureAgeUs: UInt32,
        payload: Data
    ) {
        self.flags = flags
        self.capture10us = capture10us
        self.frame = frame
        self.refFrame = refFrame
        self.frameBytes = frameBytes
        self.dataShards = dataShards
        self.parityShards = parityShards
        self.shard = shard
        self.encode10us = encode10us
        self.sendTimeUs = sendTimeUs
        self.captureAgeUs = captureAgeUs
        self.payload = payload
    }
}

public struct ScreenCursorShapeChunk: Equatable, Sendable {
    public var width: UInt16
    public var height: UInt16
    public var chunkIndex: UInt8
    public var chunkTotal: UInt8
    public var bytes: Data

    public init(width: UInt16, height: UInt16, chunkIndex: UInt8, chunkTotal: UInt8, bytes: Data) {
        self.width = width
        self.height = height
        self.chunkIndex = chunkIndex
        self.chunkTotal = chunkTotal
        self.bytes = bytes
    }
}

public struct ScreenCursorPacket: Equatable, Sendable {
    public var flags: ScreenCursorFlags
    public var shapeGen: UInt16
    public var x: Int16
    public var y: Int16
    public var hotspotX: UInt16
    public var hotspotY: UInt16
    public var shape: ScreenCursorShapeChunk?
    public var standardShapeId: UInt8?

    public init(
        flags: ScreenCursorFlags,
        shapeGen: UInt16,
        x: Int16,
        y: Int16,
        hotspotX: UInt16,
        hotspotY: UInt16,
        shape: ScreenCursorShapeChunk? = nil,
        standardShapeId: UInt8? = nil
    ) {
        self.flags = flags
        self.shapeGen = shapeGen
        self.x = x
        self.y = y
        self.hotspotX = hotspotX
        self.hotspotY = hotspotY
        self.shape = shape
        self.standardShapeId = standardShapeId
    }
}

public struct ScreenAudioPacket: Equatable, Sendable {
    public var flags: ScreenAudioFlags
    public var seq: UInt32
    public var sendTimeUs: UInt32
    public var captureAgeUs: UInt32
    public var primary: Data
    public var previous: Data?

    public init(
        flags: ScreenAudioFlags,
        seq: UInt32,
        sendTimeUs: UInt32,
        captureAgeUs: UInt32,
        primary: Data,
        previous: Data? = nil
    ) {
        self.flags = flags
        self.seq = seq
        self.sendTimeUs = sendTimeUs
        self.captureAgeUs = captureAgeUs
        self.primary = primary
        self.previous = previous
    }
}

public struct ScreenProbePacket: Equatable, Sendable {
    public var probeId: UInt16
    public var token: Data
    public var datagramBytes: UInt16

    public init(probeId: UInt16, token: Data, datagramBytes: UInt16) {
        self.probeId = probeId
        self.token = token
        self.datagramBytes = datagramBytes
    }
}

public struct ScreenPongPacket: Equatable, Sendable {
    public var seq: UInt32
    public var clientTimeUs: UInt64
    public var hostReceiveUs: UInt64
    public var hostSendUs: UInt64

    public init(seq: UInt32, clientTimeUs: UInt64, hostReceiveUs: UInt64, hostSendUs: UInt64) {
        self.seq = seq
        self.clientTimeUs = clientTimeUs
        self.hostReceiveUs = hostReceiveUs
        self.hostSendUs = hostSendUs
    }
}

public struct ScreenIdlePacket: Equatable, Sendable {
    public var state: ScreenIdleState
    public var newestFrame: UInt32
    public var sendTimeUs: UInt32

    public init(state: ScreenIdleState, newestFrame: UInt32, sendTimeUs: UInt32) {
        self.state = state
        self.newestFrame = newestFrame
        self.sendTimeUs = sendTimeUs
    }
}

public struct ScreenEndPacket: Equatable, Sendable {
    public var reason: ScreenEndReason
    public var rawReason: UInt8

    public init(reason: ScreenEndReason, rawReason: UInt8) {
        self.reason = reason
        self.rawReason = rawReason
    }
}

public struct ScreenPingPacket: Equatable, Sendable {
    public var seq: UInt32
    public var clientTimeUs: UInt64

    public init(seq: UInt32, clientTimeUs: UInt64) {
        self.seq = seq
        self.clientTimeUs = clientTimeUs
    }
}

public struct ScreenProbeAckPacket: Equatable, Sendable {
    public var probeId: UInt16
    public var datagramBytes: UInt16
    public var token: Data

    public init(probeId: UInt16, datagramBytes: UInt16, token: Data) {
        self.probeId = probeId
        self.datagramBytes = datagramBytes
        self.token = token
    }
}

public struct ScreenFrameTiming: Equatable, Sendable {
    public var frame: UInt32
    public var firstArrivalUs: UInt32
    public var spanUs: UInt16
    public var packets: UInt16

    public init(frame: UInt32, firstArrivalUs: UInt32, spanUs: UInt16, packets: UInt16) {
        self.frame = frame
        self.firstArrivalUs = firstArrivalUs
        self.spanUs = spanUs
        self.packets = packets
    }
}

public struct ScreenReportPacket: Equatable, Sendable {
    public var flags: ScreenReportFlags
    public var ackFrame: UInt32
    public var ackMask: UInt32
    public var highestFrame: UInt32
    public var highestPacket: UInt32
    public var receivedPackets: UInt32
    public var echoSendTimeUs: UInt32
    public var echoArrivalUs: UInt32
    public var holdUs: UInt16
    public var maxLossRun: UInt16
    public var pipelineUs: UInt16
    public var decode10us: UInt16
    public var timing: [ScreenFrameTiming]
    public var gapFrame: UInt32
    public var needed: [UInt8]

    public init(
        flags: ScreenReportFlags = [],
        ackFrame: UInt32 = 0,
        ackMask: UInt32 = 0,
        highestFrame: UInt32 = 0,
        highestPacket: UInt32 = 0,
        receivedPackets: UInt32 = 0,
        echoSendTimeUs: UInt32 = 0,
        echoArrivalUs: UInt32 = 0,
        holdUs: UInt16 = ScreenMediaConstants.nothingToEchoHoldUs,
        maxLossRun: UInt16 = 0,
        pipelineUs: UInt16 = 0,
        decode10us: UInt16 = 0,
        timing: [ScreenFrameTiming] = [],
        gapFrame: UInt32 = 0,
        needed: [UInt8] = []
    ) {
        self.flags = flags
        self.ackFrame = ackFrame
        self.ackMask = ackMask
        self.highestFrame = highestFrame
        self.highestPacket = highestPacket
        self.receivedPackets = receivedPackets
        self.echoSendTimeUs = echoSendTimeUs
        self.echoArrivalUs = echoArrivalUs
        self.holdUs = holdUs
        self.maxLossRun = maxLossRun
        self.pipelineUs = pipelineUs
        self.decode10us = decode10us
        self.timing = timing
        self.gapFrame = gapFrame
        self.needed = needed
    }
}

public enum ScreenInboundMessage: Equatable, Sendable {
    case video(ScreenVideoPacket)
    case audio(ScreenAudioPacket)
    case probe(ScreenProbePacket)
    case pong(ScreenPongPacket)
    case idle(ScreenIdlePacket)
    case end(ScreenEndPacket)
    case cursor(ScreenCursorPacket)
}

/// Pure encoders and decoders for the protocol-6 media lane.
public enum ScreenWire {

    // MARK: - Encoders

    public static func encodePing(_ packet: ScreenPingPacket) -> Data {
        var out = Data(capacity: 16)
        out.append(ScreenMessageKind.ping.rawValue)
        out.append(contentsOf: [0, 0, 0])
        appendU32BE(&out, packet.seq)
        appendU64BE(&out, packet.clientTimeUs)
        return out
    }

    public static func encodePong(_ packet: ScreenPongPacket) -> Data {
        var out = Data(capacity: 32)
        out.append(ScreenMessageKind.pong.rawValue)
        out.append(contentsOf: [0, 0, 0])
        appendU32BE(&out, packet.seq)
        appendU64BE(&out, packet.clientTimeUs)
        appendU64BE(&out, packet.hostReceiveUs)
        appendU64BE(&out, packet.hostSendUs)
        return out
    }

    public static func encodeProbe(probeId: UInt16, token: Data, datagramBytes: Int) -> Data {
        precondition(token.count == ScreenMediaConstants.probeTokenBytes)
        var out = Data(capacity: max(12, datagramBytes - ScreenMediaConstants.clearHeaderBytes - ScreenMediaConstants.authTagBytes))
        out.append(ScreenMessageKind.probe.rawValue)
        out.append(0)
        appendU16BE(&out, probeId)
        out.append(token)
        let targetInner = datagramBytes - ScreenMediaConstants.clearHeaderBytes - ScreenMediaConstants.authTagBytes
        if targetInner > out.count {
            out.append(contentsOf: repeatElement(UInt8(0), count: targetInner - out.count))
        }
        return out
    }

    public static func encodeProbeAck(_ packet: ScreenProbeAckPacket) -> Data {
        precondition(packet.token.count == ScreenMediaConstants.probeTokenBytes)
        var out = Data(capacity: 14)
        out.append(ScreenMessageKind.probeAck.rawValue)
        out.append(0)
        appendU16BE(&out, packet.probeId)
        appendU16BE(&out, packet.datagramBytes)
        out.append(packet.token)
        return out
    }

    public static func encodeIdle(_ packet: ScreenIdlePacket) -> Data {
        var out = Data(capacity: 12)
        out.append(ScreenMessageKind.idle.rawValue)
        out.append(packet.state.rawValue)
        out.append(contentsOf: [0, 0])
        appendU32BE(&out, packet.newestFrame)
        appendU32BE(&out, packet.sendTimeUs)
        return out
    }

    public static func encodeEnd(reason: UInt8) -> Data {
        Data([ScreenMessageKind.end.rawValue, reason, 0, 0])
    }

    public static func encodeAudio(_ packet: ScreenAudioPacket) -> Data {
        let hasPrev = packet.previous != nil
        var flags = packet.flags
        if hasPrev {
            flags.insert(.redundant)
        }
        let prevLen = packet.previous?.count ?? 0
        var out = Data(capacity: ScreenMediaConstants.audioHeaderBytes + packet.primary.count + prevLen)
        out.append(ScreenMessageKind.audio.rawValue)
        out.append(flags.rawValue)
        appendU16BE(&out, UInt16(clamping: packet.primary.count))
        appendU32BE(&out, packet.seq)
        appendU32BE(&out, packet.sendTimeUs)
        appendU32BE(&out, packet.captureAgeUs)
        out.append(packet.primary)
        if let previous = packet.previous {
            out.append(previous)
        }
        return out
    }

    public static func encodeVideo(_ packet: ScreenVideoPacket) -> Data {
        var out = Data(capacity: ScreenMediaConstants.videoHeaderBytes + packet.payload.count)
        out.append(ScreenMessageKind.video.rawValue)
        out.append(packet.flags.rawValue)
        appendU16BE(&out, packet.capture10us)
        appendU32BE(&out, packet.frame)
        appendU32BE(&out, packet.refFrame)
        appendU32BE(&out, packet.frameBytes)
        appendU16BE(&out, packet.dataShards)
        appendU16BE(&out, packet.parityShards)
        appendU16BE(&out, packet.shard)
        appendU16BE(&out, packet.encode10us)
        appendU32BE(&out, packet.sendTimeUs)
        appendU32BE(&out, packet.captureAgeUs)
        out.append(packet.payload)
        return out
    }

    public static func encodeCursor(_ packet: ScreenCursorPacket) -> Data {
        var flags = packet.flags
        let shapeBytes = packet.shape.map { ScreenMediaConstants.cursorShapeHeaderBytes + $0.bytes.count } ?? 0
        let standardBytes = (packet.shape == nil && packet.standardShapeId != nil) ? 1 : 0
        if packet.shape != nil {
            flags.insert(.hasShape)
            flags.remove(.standardShape)
        } else {
            flags.remove(.hasShape)
            if packet.standardShapeId != nil {
                flags.insert(.standardShape)
            } else {
                flags.remove(.standardShape)
            }
        }
        var out = Data(capacity: ScreenMediaConstants.cursorHeaderBytes + shapeBytes + standardBytes)
        out.append(ScreenMessageKind.cursor.rawValue)
        out.append(flags.rawValue)
        appendU16BE(&out, packet.shapeGen)
        appendU16BE(&out, UInt16(bitPattern: packet.x))
        appendU16BE(&out, UInt16(bitPattern: packet.y))
        appendU16BE(&out, packet.hotspotX)
        appendU16BE(&out, packet.hotspotY)
        if let shape = packet.shape {
            appendU16BE(&out, shape.width)
            appendU16BE(&out, shape.height)
            out.append(shape.chunkIndex)
            out.append(shape.chunkTotal)
            out.append(shape.bytes)
        } else if let standardId = packet.standardShapeId {
            out.append(standardId)
        }
        return out
    }

    /// Encode the 40-byte M7 `REPORT` (`0x82`) plus timing entries and optional GAP tail.
    public static func encodeReport(_ packet: ScreenReportPacket) -> Data {
        let timing = Array(packet.timing.prefix(ScreenMediaConstants.maxTimingEntries))
        let hasGap = packet.flags.contains(.gap)
        let needed = hasGap ? Array(packet.needed.prefix(ScreenMediaConstants.maxGapBlocks)) : []
        let capacity = ScreenMediaConstants.reportFixedBytes
            + timing.count * ScreenMediaConstants.timingEntryBytes
            + (hasGap ? 4 + needed.count : 0)
        var out = Data(capacity: capacity)
        out.append(ScreenMessageKind.report.rawValue)
        out.append(packet.flags.rawValue)
        out.append(UInt8(timing.count))
        out.append(UInt8(needed.count))
        appendU32BE(&out, packet.ackFrame)
        appendU32BE(&out, packet.ackMask)
        appendU32BE(&out, packet.highestFrame)
        appendU32BE(&out, packet.highestPacket)
        appendU32BE(&out, packet.receivedPackets)
        appendU32BE(&out, packet.echoSendTimeUs)
        appendU32BE(&out, packet.echoArrivalUs)
        appendU16BE(&out, packet.holdUs)
        appendU16BE(&out, packet.maxLossRun)
        appendU16BE(&out, packet.pipelineUs)
        appendU16BE(&out, packet.decode10us)
        for entry in timing {
            appendU32BE(&out, entry.frame)
            appendU32BE(&out, entry.firstArrivalUs)
            appendU16BE(&out, entry.spanUs)
            appendU16BE(&out, entry.packets)
        }
        if hasGap {
            appendU32BE(&out, packet.gapFrame)
            out.append(contentsOf: needed)
        }
        return out
    }

    // MARK: - Big-endian helpers

    private static func appendU16BE(_ out: inout Data, _ value: UInt16) {
        out.append(UInt8(truncatingIfNeeded: value >> 8))
        out.append(UInt8(truncatingIfNeeded: value))
    }

    private static func appendU32BE(_ out: inout Data, _ value: UInt32) {
        out.append(contentsOf: SessionCrypto.bigEndianBytes(value))
    }

    private static func appendU64BE(_ out: inout Data, _ value: UInt64) {
        out.append(contentsOf: MediaCrypto.bigEndianBytes64(value))
    }
}
