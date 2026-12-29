// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.
//
// Wire constants, opcodes, flags, and limits for protocol-6 screen, sound and
// apps (satellite/docs/contract.md §Screen, sound and apps).

import Foundation

/// Protocol-6 media-lane constants pinned to `satellite/docs/contract.md`.
public enum ScreenMediaConstants {
    public static let dirUp: UInt8 = 0x00
    public static let dirDown: UInt8 = 0x01
    public static let mediaHkdfInfoPrefix = "satellite-media-v1"
    public static let viewerTagPrefix = "satellite-viewer-tag"

    public static let saltBytes = 16
    public static let viewerTagBytes = 8
    public static let clearHeaderBytes = 12
    public static let authTagBytes = 16
    public static let probeTokenBytes = 8
    public static let videoHeaderBytes = 32
    public static let audioHeaderBytes = 16
    public static let cursorHeaderBytes = 12
    public static let cursorShapeHeaderBytes = 6
    public static let videoOverheadBytes = clearHeaderBytes + videoHeaderBytes + authTagBytes

    public static let initialDatagramPayloadBytes = 1200
    public static let maxDatagramPayloadBytes = 1472
    public static let shardLimitStart = initialDatagramPayloadBytes - videoOverheadBytes
    public static let shardLimitProbed = maxDatagramPayloadBytes - videoOverheadBytes

    public static let maxDataShards = 4096
    public static let maxBlockDataShards = 128
    public static let maxFrameBytes = maxDataShards * shardLimitStart

    public static let replayWindowSize = 16384
    public static let nothingToEchoHoldUs: UInt16 = 0xFFFF
    public static let maxTimingEntries = 4
    public static let maxGapBlocks = 32
    public static let reportFixedBytes = 40
    public static let timingEntryBytes = 12

    /// DSCP AF41 (0x88) for the media lane's IPv4 TOS socket option.
    public static let dscpAf41Tos: Int32 = 0x88

    public static let lateFrameThresholdUs: UInt64 = 1000
    public static let decoderStallThresholdUs: UInt64 = 2_000_000
    public static let behindGuessTimeoutUs: UInt64 = 100_000
    public static let decodeSampleExpiryUs: UInt64 = 2_000_000
    public static let pathDelayWindowUs: UInt64 = 10_000_000
    public static let pathBehindMinDelayUs: UInt64 = 10000
    public static let lossRunWindowUs: UInt64 = 1_000_000
    public static let streamStallNoticeUs: UInt64 = 1_000_000
    public static let streamStallRefreshUs: UInt64 = 5_000_000
    public static let reportPeriodicIntervalUs: UInt64 = 100_000
    public static let openingPingIntervalMs = 50
    public static let steadyPingIntervalMs = 1000
    public static let targetsPollIntervalMs = 2000
    public static let appClosingTimeoutSeconds: Double = 10
    public static let stillPictureWakeLapseSeconds: Double = 600
    public static let audioSampleRate = 48000
    public static let audioChannels = 2
    public static let audioChannels51 = 6
    public static let audioChannels71 = 8
    public static let maxAudioChannels = 8
    public static let audioFrameUs = 5000
    public static let audioFrameSamples = 240
}

/// First byte of every decrypted media-lane payload; high bit marks client → host.
public enum ScreenMessageKind: UInt8, Sendable, Equatable {
    case video = 0x01
    case audio = 0x02
    case probe = 0x03
    case pong = 0x04
    case idle = 0x05
    case end = 0x06
    case cursor = 0x07
    case ping = 0x81
    case report = 0x82
    case probeAck = 0x83
}

/// Flags on `VIDEO` (`0x01`) packets.
public struct ScreenVideoFlags: OptionSet, Sendable, Equatable, Hashable {
    public let rawValue: UInt8

    public init(rawValue: UInt8) {
        self.rawValue = rawValue
    }

    public static let keyframe = ScreenVideoFlags(rawValue: 0x01)
    public static let repair = ScreenVideoFlags(rawValue: 0x02)
    public static let hdr10 = ScreenVideoFlags(rawValue: 0x04)
    public static let chroma444 = ScreenVideoFlags(rawValue: 0x08)
    public static let fecGf16 = ScreenVideoFlags(rawValue: 0x10)
    public static let intraOnly = ScreenVideoFlags(rawValue: 0x20)
}

/// Flags on optional downlink `CURSOR` (`0x07`) packets.
public struct ScreenCursorFlags: OptionSet, Sendable, Equatable, Hashable {
    public let rawValue: UInt8

    public init(rawValue: UInt8) {
        self.rawValue = rawValue
    }

    public static let visible = ScreenCursorFlags(rawValue: 0x01)
    public static let hasShape = ScreenCursorFlags(rawValue: 0x02)
    public static let standardShape = ScreenCursorFlags(rawValue: 0x04)
}

/// Standard OS cursor shape IDs carried on the 13-byte `CURSOR` fast path (`0x04`).
public enum ScreenStandardCursorShape: UInt8, Sendable, Equatable, Hashable {
    case custom = 0
    case arrow = 1
    case ibeam = 2
    case hand = 3
    case wait = 4
    case crosshair = 5
    case resizeNS = 6
    case resizeEW = 7
    case resizeNESW = 8
    case resizeNWSE = 9
    case move = 10
    case notAllowed = 11
}

/// Flags on `AUDIO` (`0x02`) packets (`ERR-WIRE-02`, `ERR-WIRE-20`, `AUD-2`).
public struct ScreenAudioFlags: OptionSet, Sendable, Equatable, Hashable {
    public let rawValue: UInt8

    public init(rawValue: UInt8) {
        self.rawValue = rawValue
    }

    public static let redundant = ScreenAudioFlags(rawValue: 0x01)
    public static let pcm16 = ScreenAudioFlags(rawValue: 0x02)
    public static let channelMask = ScreenAudioFlags(rawValue: 0x0C)
    public static let channelStereo = ScreenAudioFlags(rawValue: 0x04)
    public static let channel51 = ScreenAudioFlags(rawValue: 0x08)
    public static let channel71 = ScreenAudioFlags(rawValue: 0x0C)

    /// In-band channel count carried in bits `2..3` (`00` = legacy/unspecified -> `nil`).
    public var declaredChannels: Int? {
        switch rawValue & Self.channelMask.rawValue {
        case Self.channelStereo.rawValue: 2
        case Self.channel51.rawValue: 6
        case Self.channel71.rawValue: 8
        default: nil
        }
    }

    /// Encodes a channel count (`2 | 6 | 8`) into bits `2..3` (`0x00` for any other value).
    public static func channelFlag(for channels: Int) -> ScreenAudioFlags {
        switch channels {
        case 2: .channelStereo
        case 6: .channel51
        case 8: .channel71
        default: []
        }
    }
}

/// Flags on `REPORT` (`0x82`) packets.
public struct ScreenReportFlags: OptionSet, Sendable, Equatable, Hashable {
    public let rawValue: UInt8

    public init(rawValue: UInt8) {
        self.rawValue = rawValue
    }

    public static let gap = ScreenReportFlags(rawValue: 0x01)
    public static let needKeyframe = ScreenReportFlags(rawValue: 0x02)
    public static let behind = ScreenReportFlags(rawValue: 0x04)
}

/// State byte on `IDLE` (`0x05`) packets.
public enum ScreenIdleState: UInt8, Sendable, Equatable {
    case quiet = 0
    case captureBlocked = 1
}

/// Stream ending reasons shared by UDP `END` (`0x06`) and REST `ended.reason`.
/// Any unknown reason maps to `.stopped` per contract.
public enum ScreenEndReason: UInt8, Sendable, Equatable, Hashable, CaseIterable {
    case appExited = 1
    case launchFailed = 2
    case closed = 3
    case stopped = 4
    case takenOver = 5
    case disabledByHost = 6
    case captureFailed = 7
    case encoderFailed = 8
    case viewerLost = 9
    case sessionClosed = 10
    case shutdown = 11
    case restarted = 12
    case viewerFailed = 13
    case adminStopped = 14

    public var wireName: String {
        switch self {
        case .appExited: "appExited"
        case .launchFailed: "launchFailed"
        case .closed: "closed"
        case .stopped: "stopped"
        case .takenOver: "takenOver"
        case .disabledByHost: "disabledByHost"
        case .captureFailed: "captureFailed"
        case .encoderFailed: "encoderFailed"
        case .viewerLost: "viewerLost"
        case .sessionClosed: "sessionClosed"
        case .shutdown: "shutdown"
        case .restarted: "restarted"
        case .viewerFailed: "viewerFailed"
        case .adminStopped: "adminStopped"
        }
    }

    public init(wireCode: UInt8) {
        self = ScreenEndReason(rawValue: wireCode) ?? .stopped
    }

    public init(wireName: String) {
        switch wireName {
        case "appExited": self = .appExited
        case "launchFailed": self = .launchFailed
        case "closed": self = .closed
        case "stopped": self = .stopped
        case "takenOver": self = .takenOver
        case "disabledByHost": self = .disabledByHost
        case "captureFailed": self = .captureFailed
        case "encoderFailed": self = .encoderFailed
        case "viewerLost": self = .viewerLost
        case "sessionClosed": self = .sessionClosed
        case "shutdown": self = .shutdown
        case "restarted": self = .restarted
        case "viewerFailed": self = .viewerFailed
        case "adminStopped": self = .adminStopped
        default: self = .stopped
        }
    }
}
