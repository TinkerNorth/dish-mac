// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.
//
// Clean-room Moonlight / Sunshine / Apollo / Vibepollo / Wolf / Punktfunk
// vendor identification, codec capability bitmask decoding, and permission
// flags (D-98, LGPL-3.0, zero GPL code).

import Foundation

/// Protocol family supported by Dish for connecting to a PC (D-98).
public enum HostProtocolKind: String, Codable, Equatable, Hashable, CaseIterable, Sendable {
    case satellite
    case moonlight
    case punktfunk
}

/// User override inside `Custom connection › Advanced` and `Connection Detail › Advanced`.
public enum HostProtocolSelection: String, Codable, Equatable, Hashable, CaseIterable, Sendable {
    case auto
    case satellite
    case moonlight
    case punktfunk
}

/// Specific server implementation speaking the Moonlight / GameStream family.
public enum MoonlightVendorKind: String, Codable, Equatable, Hashable, Sendable {
    case apollo
    case vibepollo
    case sunshine
    case wolf
    case punktfunk
    case moonlightHost

    /// Human-readable server product name shown in pairing copy and Connection Detail.
    public var displayName: String {
        switch self {
        case .apollo: "Apollo"
        case .vibepollo: "Vibepollo"
        case .sunshine: "Sunshine"
        case .wolf: "Wolf"
        case .punktfunk: "Punktfunk"
        case .moonlightHost: "Sunshine"
        }
    }

    /// Default HTTPS admin web UI port when advertised by Sunshine/Apollo/Vibepollo.
    public var defaultAdminWebPort: UInt16? {
        switch self {
        case .apollo, .vibepollo, .sunshine: 47990
        case .wolf, .punktfunk, .moonlightHost: nil
        }
    }

    /// Whether this server natively supports Apollo virtual display & OTP pairing extensions.
    public var supportsApolloExtensions: Bool {
        self == .apollo || self == .vibepollo
    }
}

/// `ServerCodecModeSupport` bitmask values reported in `/serverinfo`.
public enum MoonlightCodecSupportFlags {
    public static let h264: UInt32 = 0x0000_0001
    public static let h264High8YUV444: UInt32 = 0x0000_0004
    public static let hevc: UInt32 = 0x0000_0100
    public static let hevcMain10: UInt32 = 0x0000_0200
    public static let hevcRext8YUV444: UInt32 = 0x0000_0400
    public static let hevcRext10YUV444: UInt32 = 0x0000_0800
    public static let av1Main8: UInt32 = 0x0001_0000
    public static let av1Main10: UInt32 = 0x0002_0000
    public static let av1High8YUV444: UInt32 = 0x0004_0000
    public static let av1High10YUV444: UInt32 = 0x0008_0000
}

/// `x-ss-general.encryptionEnabled` / `x-ss-general.encryptionSupported` flags.
public enum MoonlightEncryptionFlags {
    public static let none: UInt32 = 0x00
    public static let controlV2: UInt32 = 0x01
    public static let video: UInt32 = 0x02
    public static let audio: UInt32 = 0x04
}

/// Apollo / Vibepollo permission bitmask (non-zero when server enforces RBAC).
public enum ApolloPermissionFlags {
    public static let launchApps: UInt32 = 0x0001
    public static let inputGamepad: UInt32 = 0x0002
    public static let inputMouse: UInt32 = 0x0004
    public static let inputKeyboard: UInt32 = 0x0008
    public static let clipboardRead: UInt32 = 0x0010
    public static let clipboardWrite: UInt32 = 0x0020

    public static let allInput: UInt32 = inputGamepad | inputMouse | inputKeyboard
}

/// Pure vendor classifier operating solely on `/serverinfo` XML metadata.
public enum MoonlightVendorDetector {
    public static func detect(
        appVersion: String?,
        gfeVersion: String?,
        serverVersion: String?,
        hostname: String,
        hasVirtualDisplayMarker: Bool,
        hasOtpMarker: Bool,
        hasPermissionMarker: Bool,
        hasPunktfunkMarker: Bool
    ) -> MoonlightVendorKind {
        let combined = [appVersion, gfeVersion, serverVersion, hostname]
            .compactMap { $0?.lowercased() }
            .joined(separator: " ")
        if hasPunktfunkMarker || combined.contains("punktfunk") {
            return .punktfunk
        }
        if combined.contains("vibepollo") {
            return .vibepollo
        }
        if combined.contains("apollo") || hasVirtualDisplayMarker || hasOtpMarker || hasPermissionMarker {
            return .apollo
        }
        if combined.contains("wolf") {
            return .wolf
        }
        if combined.contains("sunshine") || appVersion?.hasPrefix("7.1.") == true {
            return .sunshine
        }
        return .moonlightHost
    }

    /// Standard `surroundAudioInfo` wire parameter `(channelMask << 16) | channelCount`.
    public static func surroundAudioInfo(channels: Int) -> String {
        switch channels {
        case 8:
            // 7.1 surround: channel mask 0x63F (FL FR FC LFE BL BR SL SR) | 8
            String((0x063F << 16) | 8)
        case 6:
            // 5.1 surround: channel mask 0x3F (FL FR FC LFE BL BR) | 6
            String((0x003F << 16) | 6)
        default:
            // 2.0 stereo: channel mask 0x03 (FL FR) | 2 = 196610
            String((0x0003 << 16) | 2)
        }
    }

    public static func channelMask(channels: Int) -> Int {
        switch channels {
        case 8: 0x063F
        case 6: 0x003F
        default: 0x0003
        }
    }
}
