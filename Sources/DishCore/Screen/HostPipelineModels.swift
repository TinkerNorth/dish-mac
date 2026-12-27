// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.
//
// D-95 additive host display/sound strategy models and capabilities DTOs
// (`dish-design/contracts/screen-telemetry.json`).

import Foundation

/// Host display strategy reported by Satellite (`auto`, `virtual_driver_encode`,
/// `virtual_capture`, `physical_mirror`). Unknown strings decode leniently.
public enum ScreenDisplayStrategy: Equatable, Hashable, Sendable {
    case auto
    case virtualDriverEncode
    case virtualCapture
    case physicalMirror
    case unknown(String)

    public var wireName: String {
        switch self {
        case .auto: "auto"
        case .virtualDriverEncode: "virtual_driver_encode"
        case .virtualCapture: "virtual_capture"
        case .physicalMirror: "physical_mirror"
        case let .unknown(raw): raw
        }
    }

    public init(wireName: String) {
        switch wireName {
        case "auto": self = .auto
        case "virtual_driver_encode": self = .virtualDriverEncode
        case "virtual_capture": self = .virtualCapture
        case "physical_mirror": self = .physicalMirror
        default: self = .unknown(wireName)
        }
    }

    public var isVirtual: Bool {
        self == .virtualDriverEncode || self == .virtualCapture
    }
}

extension ScreenDisplayStrategy: Codable {
    public init(from decoder: Decoder) throws {
        let single = try decoder.singleValueContainer()
        let raw = (try? single.decode(String.self)) ?? ""
        self.init(wireName: raw)
    }

    public func encode(to encoder: Encoder) throws {
        var single = encoder.singleValueContainer()
        try single.encode(wireName)
    }
}

/// Host sound capture strategy reported by Satellite (`auto`, `virtual_sink`,
/// `loopback_shared`). Unknown strings decode leniently.
public enum ScreenSoundStrategy: Equatable, Hashable, Sendable {
    case auto
    case virtualSink
    case loopbackShared
    case unknown(String)

    public var wireName: String {
        switch self {
        case .auto: "auto"
        case .virtualSink: "virtual_sink"
        case .loopbackShared: "loopback_shared"
        case let .unknown(raw): raw
        }
    }

    public init(wireName: String) {
        switch wireName {
        case "auto": self = .auto
        case "virtual_sink": self = .virtualSink
        case "loopback_shared": self = .loopbackShared
        default: self = .unknown(wireName)
        }
    }
}

extension ScreenSoundStrategy: Codable {
    public init(from decoder: Decoder) throws {
        let single = try decoder.singleValueContainer()
        let raw = (try? single.decode(String.self)) ?? ""
        self.init(wireName: raw)
    }

    public func encode(to encoder: Encoder) throws {
        var single = encoder.singleValueContainer()
        try single.encode(wireName)
    }
}

/// Host configured HDR setting (`auto`, `sdr`, `hdr10`).
public enum ScreenHdrMode: Equatable, Hashable, Sendable {
    case auto
    case sdr
    case hdr10
    case unknown(String)

    public var wireName: String {
        switch self {
        case .auto: "auto"
        case .sdr: "sdr"
        case .hdr10: "hdr10"
        case let .unknown(raw): raw
        }
    }

    public init(wireName: String) {
        switch wireName {
        case "auto": self = .auto
        case "sdr": self = .sdr
        case "hdr10": self = .hdr10
        default: self = .unknown(wireName)
        }
    }
}

extension ScreenHdrMode: Codable {
    public init(from decoder: Decoder) throws {
        let single = try decoder.singleValueContainer()
        let raw = (try? single.decode(String.self)) ?? ""
        self.init(wireName: raw)
    }

    public func encode(to encoder: Encoder) throws {
        var single = encoder.singleValueContainer()
        try single.encode(wireName)
    }
}

/// Active dynamic range profile of a stream (`sdr`, `hdr10`).
public enum ScreenDynamicRange: Equatable, Hashable, Sendable {
    case sdr
    case hdr10
    case unknown(String)

    public var wireName: String {
        switch self {
        case .sdr: "sdr"
        case .hdr10: "hdr10"
        case let .unknown(raw): raw
        }
    }

    public init(wireName: String) {
        switch wireName {
        case "sdr": self = .sdr
        case "hdr10": self = .hdr10
        default: self = .unknown(wireName)
        }
    }
}

extension ScreenDynamicRange: Codable {
    public init(from decoder: Decoder) throws {
        let single = try decoder.singleValueContainer()
        let raw = (try? single.decode(String.self)) ?? ""
        self.init(wireName: raw)
    }

    public func encode(to encoder: Encoder) throws {
        var single = encoder.singleValueContainer()
        try single.encode(wireName)
    }
}

/// Active wire color space of a stream (`bt709`, `bt2020pq`).
public enum ScreenColorSpace: Equatable, Hashable, Sendable {
    case bt709
    case bt2020pq
    case unknown(String)

    public var wireName: String {
        switch self {
        case .bt709: "bt709"
        case .bt2020pq: "bt2020pq"
        case let .unknown(raw): raw
        }
    }

    public init(wireName: String) {
        switch wireName {
        case "bt709": self = .bt709
        case "bt2020pq": self = .bt2020pq
        default: self = .unknown(wireName)
        }
    }
}

extension ScreenColorSpace: Codable {
    public init(from decoder: Decoder) throws {
        let single = try decoder.singleValueContainer()
        let raw = (try? single.decode(String.self)) ?? ""
        self.init(wireName: raw)
    }

    public func encode(to encoder: Encoder) throws {
        var single = encoder.singleValueContainer()
        try single.encode(wireName)
    }
}

/// One advertised host strategy entry in `capabilities.host.{screen,sound}.strategies[]`.
public struct HostStrategyOption: Decodable, Equatable, Hashable, Sendable {
    public var id: String
    public var supported: Bool
    public var available: Bool
    public var reason: String?

    public init(id: String, supported: Bool = false, available: Bool = false, reason: String? = nil) {
        self.id = id
        self.supported = supported
        self.available = available
        self.reason = reason
    }

    private enum CodingKeys: String, CodingKey { case id, supported, available, reason }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decodeIfPresent(String.self, forKey: .id) ?? ""
        supported = try container.decodeIfPresent(Bool.self, forKey: .supported) ?? false
        available = try container.decodeIfPresent(Bool.self, forKey: .available) ?? false
        let rawReason = try container.decodeIfPresent(String.self, forKey: .reason)
        reason = (rawReason?.isEmpty ?? true) ? nil : rawReason
    }
}

/// Host virtual display driver summary in `capabilities.host.screen.virtualDisplayDriver`.
public struct HostVirtualDisplayDriver: Decodable, Equatable, Hashable, Sendable {
    public var id: String
    public var installed: Bool
    public var version: String?
    public var bundledVersion: String?
    public var versionState: String?
    public var inDriverEncode: Bool
    public var maxRefreshHz: Int

    public init(
        id: String = "none",
        installed: Bool = false,
        version: String? = nil,
        bundledVersion: String? = nil,
        versionState: String? = nil,
        inDriverEncode: Bool = false,
        maxRefreshHz: Int = 0
    ) {
        self.id = id
        self.installed = installed
        self.version = version
        self.bundledVersion = bundledVersion
        self.versionState = versionState
        self.inDriverEncode = inDriverEncode
        self.maxRefreshHz = maxRefreshHz
    }

    private enum CodingKeys: String, CodingKey {
        case id, installed, version, bundledVersion, versionState, inDriverEncode, maxRefreshHz
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decodeIfPresent(String.self, forKey: .id) ?? "none"
        installed = try container.decodeIfPresent(Bool.self, forKey: .installed) ?? false
        version = try container.decodeIfPresent(String.self, forKey: .version)
        bundledVersion = try container.decodeIfPresent(String.self, forKey: .bundledVersion)
        versionState = try container.decodeIfPresent(String.self, forKey: .versionState)
        inDriverEncode = try container.decodeIfPresent(Bool.self, forKey: .inDriverEncode) ?? false
        maxRefreshHz = try container.decodeIfPresent(Int.self, forKey: .maxRefreshHz) ?? 0
    }
}

/// One privacy-redacted host display entry in `capabilities.host.screen.displays[]`.
public struct HostDisplayInfo: Decodable, Equatable, Hashable, Sendable {
    public var id: String
    public var label: String
    public var width: Int
    public var height: Int
    public var refreshHz: Int
    public var hdr10: Bool
    public var primary: Bool
    public var isVirtual: Bool

    public init(
        id: String = "",
        label: String = "",
        width: Int = 0,
        height: Int = 0,
        refreshHz: Int = 0,
        hdr10: Bool = false,
        primary: Bool = false,
        isVirtual: Bool = false
    ) {
        self.id = id
        self.label = label
        self.width = width
        self.height = height
        self.refreshHz = refreshHz
        self.hdr10 = hdr10
        self.primary = primary
        self.isVirtual = isVirtual
    }

    private enum CodingKeys: String, CodingKey {
        case id, label, width, height, refreshHz, hdr10, primary
        case isVirtual = "virtual"
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decodeIfPresent(String.self, forKey: .id) ?? ""
        label = try container.decodeIfPresent(String.self, forKey: .label) ?? ""
        width = try container.decodeIfPresent(Int.self, forKey: .width) ?? 0
        height = try container.decodeIfPresent(Int.self, forKey: .height) ?? 0
        refreshHz = try container.decodeIfPresent(Int.self, forKey: .refreshHz) ?? 0
        hdr10 = try container.decodeIfPresent(Bool.self, forKey: .hdr10) ?? false
        primary = try container.decodeIfPresent(Bool.self, forKey: .primary) ?? false
        isVirtual = try container.decodeIfPresent(Bool.self, forKey: .isVirtual) ?? false
    }
}
