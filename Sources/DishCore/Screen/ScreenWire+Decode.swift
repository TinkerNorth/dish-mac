// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Foundation

/// Decoders for protocol-6 media-lane inner messages.
public extension ScreenWire {

    /// Decode a server → client inner message. Unknown message kinds return nil (ignored).
    static func decodeInbound(_ inner: Data, datagramBytes: Int) -> ScreenInboundMessage? {
        guard let kindByte = inner.first, let kind = ScreenMessageKind(rawValue: kindByte) else {
            return nil
        }
        switch kind {
        case .video: return decodeVideo(inner).map { .video($0) }
        case .audio: return decodeAudio(inner).map { .audio($0) }
        case .probe: return decodeProbe(inner, datagramBytes: datagramBytes).map { .probe($0) }
        case .pong: return decodePong(inner).map { .pong($0) }
        case .idle: return decodeIdle(inner).map { .idle($0) }
        case .end: return decodeEnd(inner).map { .end($0) }
        case .cursor: return decodeCursor(inner).map { .cursor($0) }
        case .ping, .report, .probeAck: return nil
        }
    }

    static func decodeVideo(_ inner: Data) -> ScreenVideoPacket? {
        guard inner.count >= ScreenMediaConstants.videoHeaderBytes,
              inner.byte(0) == ScreenMessageKind.video.rawValue else
        {
            return nil
        }
        let payloadStart = inner.startIndex + ScreenMediaConstants.videoHeaderBytes
        return ScreenVideoPacket(
            flags: ScreenVideoFlags(rawValue: inner.byte(1)),
            capture10us: inner.u16BE(2),
            frame: u32BE(inner, at: 4),
            refFrame: u32BE(inner, at: 8),
            frameBytes: u32BE(inner, at: 12),
            dataShards: inner.u16BE(16),
            parityShards: inner.u16BE(18),
            shard: inner.u16BE(20),
            encode10us: inner.u16BE(22),
            sendTimeUs: u32BE(inner, at: 24),
            captureAgeUs: u32BE(inner, at: 28),
            payload: inner[payloadStart...]
        )
    }

    static func decodeCursor(_ inner: Data) -> ScreenCursorPacket? {
        guard inner.count >= ScreenMediaConstants.cursorHeaderBytes,
              inner.byte(0) == ScreenMessageKind.cursor.rawValue else
        {
            return nil
        }
        let flags = ScreenCursorFlags(rawValue: inner.byte(1))
        let shape: ScreenCursorShapeChunk?
        var standardShapeId: UInt8?
        if flags.contains(.hasShape) {
            let minShapeBytes = ScreenMediaConstants.cursorHeaderBytes + ScreenMediaConstants.cursorShapeHeaderBytes
            guard inner.count >= minShapeBytes else { return nil }
            let bodyStart = inner.startIndex + minShapeBytes
            shape = ScreenCursorShapeChunk(
                width: inner.u16BE(12),
                height: inner.u16BE(14),
                chunkIndex: inner.byte(16),
                chunkTotal: inner.byte(17),
                bytes: inner[bodyStart...]
            )
        } else {
            shape = nil
            if flags.contains(.standardShape) {
                guard inner.count >= ScreenMediaConstants.cursorHeaderBytes + 1 else { return nil }
                standardShapeId = inner.byte(12)
            }
        }
        return ScreenCursorPacket(
            flags: flags,
            shapeGen: inner.u16BE(2),
            x: Int16(bitPattern: inner.u16BE(4)),
            y: Int16(bitPattern: inner.u16BE(6)),
            hotspotX: inner.u16BE(8),
            hotspotY: inner.u16BE(10),
            shape: shape,
            standardShapeId: standardShapeId
        )
    }

    static func decodeAudio(_ inner: Data) -> ScreenAudioPacket? {
        guard inner.count >= ScreenMediaConstants.audioHeaderBytes,
              inner.byte(0) == ScreenMessageKind.audio.rawValue else
        {
            return nil
        }
        let flags = ScreenAudioFlags(rawValue: inner.byte(1))
        let primaryLen = Int(inner.u16BE(2))
        let primaryStart = inner.startIndex + ScreenMediaConstants.audioHeaderBytes
        let primaryEnd = primaryStart + primaryLen
        guard primaryLen > 0, primaryEnd <= inner.endIndex else { return nil }
        let primary = inner[primaryStart ..< primaryEnd]
        let previous: Data? = if flags.contains(.redundant), primaryEnd < inner.endIndex {
            inner[primaryEnd...]
        } else {
            nil
        }
        return ScreenAudioPacket(
            flags: flags,
            seq: u32BE(inner, at: 4),
            sendTimeUs: u32BE(inner, at: 8),
            captureAgeUs: u32BE(inner, at: 12),
            primary: primary,
            previous: previous
        )
    }

    static func decodeProbe(_ inner: Data, datagramBytes: Int) -> ScreenProbePacket? {
        guard inner.count >= 12, inner.byte(0) == ScreenMessageKind.probe.rawValue else { return nil }
        let tokenStart = inner.startIndex + 4
        let token = Data(inner[tokenStart ..< tokenStart + ScreenMediaConstants.probeTokenBytes])
        return ScreenProbePacket(probeId: inner.u16BE(2), token: token, datagramBytes: UInt16(clamping: datagramBytes))
    }

    static func decodePong(_ inner: Data) -> ScreenPongPacket? {
        guard inner.count >= 32, inner.byte(0) == ScreenMessageKind.pong.rawValue else { return nil }
        return ScreenPongPacket(
            seq: u32BE(inner, at: 4),
            clientTimeUs: u64BE(inner, at: 8),
            hostReceiveUs: u64BE(inner, at: 16),
            hostSendUs: u64BE(inner, at: 24)
        )
    }

    static func decodeIdle(_ inner: Data) -> ScreenIdlePacket? {
        guard inner.count >= 12, inner.byte(0) == ScreenMessageKind.idle.rawValue else { return nil }
        let state = ScreenIdleState(rawValue: inner.byte(1)) ?? .quiet
        return ScreenIdlePacket(state: state, newestFrame: u32BE(inner, at: 4), sendTimeUs: u32BE(inner, at: 8))
    }

    static func decodeEnd(_ inner: Data) -> ScreenEndPacket? {
        guard inner.count >= 4, inner.byte(0) == ScreenMessageKind.end.rawValue else { return nil }
        let raw = inner.byte(1)
        return ScreenEndPacket(reason: ScreenEndReason(wireCode: raw), rawReason: raw)
    }

    static func decodeReport(_ inner: Data) -> ScreenReportPacket? {
        guard inner.count >= ScreenMediaConstants.reportFixedBytes,
              inner.byte(0) == ScreenMessageKind.report.rawValue else
        {
            return nil
        }
        let flags = ScreenReportFlags(rawValue: inner.byte(1))
        let timingCount = Int(inner.byte(2))
        let neededCount = Int(inner.byte(3))
        let hasGap = flags.contains(.gap)
        guard timingCount <= ScreenMediaConstants.maxTimingEntries,
              neededCount <= ScreenMediaConstants.maxGapBlocks,
              hasGap || neededCount == 0 else
        {
            return nil
        }
        let timingEnd = ScreenMediaConstants.reportFixedBytes + timingCount * ScreenMediaConstants.timingEntryBytes
        guard inner.count >= timingEnd + (hasGap ? 4 + neededCount : 0) else { return nil }
        let timing = decodeTimingEntries(inner, count: timingCount)
        let gapFrame = hasGap ? u32BE(inner, at: timingEnd) : 0
        let needed: [UInt8] = hasGap && neededCount > 0
            ? Array(inner[(inner.startIndex + timingEnd + 4) ..< (inner.startIndex + timingEnd + 4 + neededCount)])
            : []
        return ScreenReportPacket(
            flags: flags,
            ackFrame: u32BE(inner, at: 4),
            ackMask: u32BE(inner, at: 8),
            highestFrame: u32BE(inner, at: 12),
            highestPacket: u32BE(inner, at: 16),
            receivedPackets: u32BE(inner, at: 20),
            echoSendTimeUs: u32BE(inner, at: 24),
            echoArrivalUs: u32BE(inner, at: 28),
            holdUs: inner.u16BE(32),
            maxLossRun: inner.u16BE(34),
            pipelineUs: inner.u16BE(36),
            decode10us: inner.u16BE(38),
            timing: timing,
            gapFrame: gapFrame,
            needed: needed
        )
    }

    private static func decodeTimingEntries(_ inner: Data, count: Int) -> [ScreenFrameTiming] {
        var timing: [ScreenFrameTiming] = []
        timing.reserveCapacity(count)
        for idx in 0 ..< count {
            let offset = ScreenMediaConstants.reportFixedBytes + idx * ScreenMediaConstants.timingEntryBytes
            timing.append(ScreenFrameTiming(
                frame: u32BE(inner, at: offset),
                firstArrivalUs: u32BE(inner, at: offset + 4),
                spanUs: inner.u16BE(offset + 8),
                packets: inner.u16BE(offset + 10)
            ))
        }
        return timing
    }

    static func u32BE(_ data: Data, at offset: Int) -> UInt32 {
        UInt32(data.byte(offset)) << 24
            | UInt32(data.byte(offset + 1)) << 16
            | UInt32(data.byte(offset + 2)) << 8
            | UInt32(data.byte(offset + 3))
    }

    static func u64BE(_ data: Data, at offset: Int) -> UInt64 {
        (UInt64(u32BE(data, at: offset)) << 32) | UInt64(u32BE(data, at: offset + 4))
    }
}
