// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.
//
// D-95 additive `capabilities.host.{screen,sound}` DTOs and combined
// `HostPipelineCapabilities` summary (`contracts/screen-telemetry.json`).

import Foundation

/// Extended `capabilities.host.screen` block (backward-compatible with pre-D-95 Satellites).
public struct HostScreenCapabilities: Decodable, Equatable, Hashable, Sendable {
    public var supported = false
    public var available = false
    public var strategyConfigured: ScreenDisplayStrategy?
    public var strategyActive: ScreenDisplayStrategy?
    public var strategies: [HostStrategyOption] = []
    public var virtualDisplayDriver: HostVirtualDisplayDriver?
    public var hdrMode: ScreenHdrMode?
    public var hdr10Supported: Bool?
    public var matchClientMode: Bool?
    public var refreshMultiplier: String?
    public var blankPhysicalSupported: Bool?
    public var blankPhysicalEnabled: Bool?
    public var encoderName: String?
    public var softwareEncoder: Bool?
    public var displays: [HostDisplayInfo] = []

    public init(
        supported: Bool = false,
        available: Bool = false,
        strategyConfigured: ScreenDisplayStrategy? = nil,
        strategyActive: ScreenDisplayStrategy? = nil,
        strategies: [HostStrategyOption] = [],
        virtualDisplayDriver: HostVirtualDisplayDriver? = nil,
        hdrMode: ScreenHdrMode? = nil,
        hdr10Supported: Bool? = nil,
        matchClientMode: Bool? = nil,
        refreshMultiplier: String? = nil,
        blankPhysicalSupported: Bool? = nil,
        blankPhysicalEnabled: Bool? = nil,
        encoderName: String? = nil,
        softwareEncoder: Bool? = nil,
        displays: [HostDisplayInfo] = []
    ) {
        self.supported = supported
        self.available = available
        self.strategyConfigured = strategyConfigured
        self.strategyActive = strategyActive
        self.strategies = strategies
        self.virtualDisplayDriver = virtualDisplayDriver
        self.hdrMode = hdrMode
        self.hdr10Supported = hdr10Supported
        self.matchClientMode = matchClientMode
        self.refreshMultiplier = refreshMultiplier
        self.blankPhysicalSupported = blankPhysicalSupported
        self.blankPhysicalEnabled = blankPhysicalEnabled
        self.encoderName = encoderName
        self.softwareEncoder = softwareEncoder
        self.displays = displays
    }

    private enum CodingKeys: String, CodingKey {
        case supported, available, strategyConfigured, strategyActive, strategies
        case virtualDisplayDriver, hdrMode, hdr10Supported, matchClientMode
        case refreshMultiplier, blankPhysicalSupported, blankPhysicalEnabled
        case encoderName, softwareEncoder, displays
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        supported = try container.decodeIfPresent(Bool.self, forKey: .supported) ?? false
        available = try container.decodeIfPresent(Bool.self, forKey: .available) ?? false
        strategyConfigured = try container.decodeIfPresent(ScreenDisplayStrategy.self, forKey: .strategyConfigured)
        strategyActive = try container.decodeIfPresent(ScreenDisplayStrategy.self, forKey: .strategyActive)
        strategies = (try? container.decodeIfPresent([HostStrategyOption].self, forKey: .strategies)) ?? []
        virtualDisplayDriver = try? container.decodeIfPresent(HostVirtualDisplayDriver.self, forKey: .virtualDisplayDriver)
        hdrMode = try container.decodeIfPresent(ScreenHdrMode.self, forKey: .hdrMode)
        hdr10Supported = try container.decodeIfPresent(Bool.self, forKey: .hdr10Supported)
        matchClientMode = try container.decodeIfPresent(Bool.self, forKey: .matchClientMode)
        refreshMultiplier = try container.decodeIfPresent(String.self, forKey: .refreshMultiplier)
        blankPhysicalSupported = try container.decodeIfPresent(Bool.self, forKey: .blankPhysicalSupported)
        blankPhysicalEnabled = try container.decodeIfPresent(Bool.self, forKey: .blankPhysicalEnabled)
        let rawEncoder = try container.decodeIfPresent(String.self, forKey: .encoderName)
        encoderName = (rawEncoder?.isEmpty ?? true) ? nil : rawEncoder
        softwareEncoder = try container.decodeIfPresent(Bool.self, forKey: .softwareEncoder)
        displays = (try? container.decodeIfPresent([HostDisplayInfo].self, forKey: .displays)) ?? []
    }

    /// True when the host advertised any D-95 strategy or encoder metadata.
    public var hasStrategyMetadata: Bool {
        strategyActive != nil
            || strategyConfigured != nil
            || hdrMode != nil
            || hdr10Supported != nil
            || softwareEncoder != nil
            || encoderName != nil
            || virtualDisplayDriver != nil
    }
}

/// Extended `capabilities.host.sound` block (backward-compatible with pre-D-95 Satellites).
public struct HostSoundCapabilities: Decodable, Equatable, Hashable, Sendable {
    public var supported = false
    public var available = false
    public var strategyConfigured: ScreenSoundStrategy?
    public var strategyActive: ScreenSoundStrategy?
    public var strategies: [HostStrategyOption] = []
    public var periodMs: Double?

    public init(
        supported: Bool = false,
        available: Bool = false,
        strategyConfigured: ScreenSoundStrategy? = nil,
        strategyActive: ScreenSoundStrategy? = nil,
        strategies: [HostStrategyOption] = [],
        periodMs: Double? = nil
    ) {
        self.supported = supported
        self.available = available
        self.strategyConfigured = strategyConfigured
        self.strategyActive = strategyActive
        self.strategies = strategies
        self.periodMs = periodMs
    }

    private enum CodingKeys: String, CodingKey {
        case supported, available, strategyConfigured, strategyActive, strategies, periodMs
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        supported = try container.decodeIfPresent(Bool.self, forKey: .supported) ?? false
        available = try container.decodeIfPresent(Bool.self, forKey: .available) ?? false
        strategyConfigured = try container.decodeIfPresent(ScreenSoundStrategy.self, forKey: .strategyConfigured)
        strategyActive = try container.decodeIfPresent(ScreenSoundStrategy.self, forKey: .strategyActive)
        strategies = (try? container.decodeIfPresent([HostStrategyOption].self, forKey: .strategies)) ?? []
        periodMs = try container.decodeIfPresent(Double.self, forKey: .periodMs)
    }

    public var hasStrategyMetadata: Bool {
        strategyActive != nil || strategyConfigured != nil
    }
}

/// Concise combined host pipeline summary carried on `ScreenAccessFacts`
/// for `Connection Detail › Screen and sound › Host pipeline`.
public struct HostPipelineCapabilities: Equatable, Hashable, Sendable {
    public var strategyConfigured: ScreenDisplayStrategy?
    public var strategyActive: ScreenDisplayStrategy?
    public var hdrMode: ScreenHdrMode?
    public var hdr10Supported: Bool?
    public var encoderName: String?
    public var softwareEncoder: Bool
    public var soundStrategyConfigured: ScreenSoundStrategy?
    public var soundStrategyActive: ScreenSoundStrategy?
    public var driverInstalled: Bool?
    public var virtualDisplayDriverId: String?
    public var soundPeriodMs: Double?

    public init(
        strategyConfigured: ScreenDisplayStrategy? = nil,
        strategyActive: ScreenDisplayStrategy? = nil,
        hdrMode: ScreenHdrMode? = nil,
        hdr10Supported: Bool? = nil,
        encoderName: String? = nil,
        softwareEncoder: Bool = false,
        soundStrategyConfigured: ScreenSoundStrategy? = nil,
        soundStrategyActive: ScreenSoundStrategy? = nil,
        driverInstalled: Bool? = nil,
        virtualDisplayDriverId: String? = nil,
        soundPeriodMs: Double? = nil
    ) {
        self.strategyConfigured = strategyConfigured
        self.strategyActive = strategyActive
        self.hdrMode = hdrMode
        self.hdr10Supported = hdr10Supported
        self.encoderName = encoderName
        self.softwareEncoder = softwareEncoder
        self.soundStrategyConfigured = soundStrategyConfigured
        self.soundStrategyActive = soundStrategyActive
        self.driverInstalled = driverInstalled
        self.virtualDisplayDriverId = virtualDisplayDriverId
        self.soundPeriodMs = soundPeriodMs
    }
}
